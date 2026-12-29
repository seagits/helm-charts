#!/usr/bin/env bash
# Enforcement test of the application chart's NetworkPolicy on a kind cluster with Calico.
# Usage: ci/enforce-kind.sh (edit CTX to your kind context). Needs helm, kubectl, the python:3.12-slim image on the node.
# Works only in its own namespace. Every kubectl call names the context explicitly. Namespace `access`
# is only READ (before and after) to prove it is not disturbed. Cleans up its own namespace at the end.
set -u
CTX="${CTX:-kind-agentstudio-rig}"
NS="netaccess-e2e"
# Chart under test is the parent folder. Generated files go to a temp dir (kept on failure).
HERE="$(mktemp -d)"
CHART="$(cd "$(dirname "$0")/.." && pwd)"
echo "work dir: $HERE"
K() { kubectl --context "$CTX" "$@"; }
PASS=0; FAIL=0
ok()   { echo "PASS  $1"; PASS=$((PASS+1)); }
bad()  { echo "FAIL  $1"; FAIL=$((FAIL+1)); }

cleanup() {
  K delete namespace "$NS" --ignore-not-found --wait=false >/dev/null 2>&1
}
trap cleanup EXIT

echo "== before: namespace access (read only)"
K -n access get pods -o name 2>/dev/null | sort > "$HERE/access-before.txt"
K -n access get networkpolicy -o name 2>/dev/null | sort > "$HERE/access-netpol-before.txt"
wc -l < "$HERE/access-before.txt"

if K get namespace "$NS" >/dev/null 2>&1; then echo "namespace $NS already exists: stop"; exit 2; fi
K create namespace "$NS" >/dev/null
K label namespace "$NS" purpose=netaccess-e2e --overwrite >/dev/null

# Values: srv (ingress restricted to cli-inst), srv0 (default, no policy), cli (egress restricted to srv).
common='image:
  repository: docker.io/library/python
  tag: "3.12-slim"
  pullPolicy: IfNotPresent
command: ["python", "-m", "http.server", "8080"]
replicaCount: 1
service:
  type: ClusterIP
  port: 8080
  targetPort: 8080
readinessProbe:
  httpGet:
    path: /
    port: http
  periodSeconds: 2
'
printf '%s\nfullnameOverride: srv\npodLabels:\n  seagit.io/instance: srv-inst\nnetworkAccess:\n  enabled: true\n  ingress:\n    mode: public_and_apps\n    peers:\n      - namespace: %s\n        instance: cli-inst\n' "$common" "$NS" > "$HERE/values-srv.yaml"
printf '%s\nfullnameOverride: srv0\npodLabels:\n  seagit.io/instance: srv0-inst\nnetworkAccess:\n  enabled: false\n' "$common" > "$HERE/values-srv0.yaml"
printf '%s\nfullnameOverride: cli\npodLabels:\n  seagit.io/instance: cli-inst\nnetworkAccess:\n  enabled: true\n  egress:\n    mode: restricted\n    peers:\n      - namespace: %s\n        instance: srv-inst\n' "$common" "$NS" > "$HERE/values-cli.yaml"

for rel in srv srv0 cli; do
  helm template "$rel" "$CHART" -n "$NS" -f "$HERE/values-$rel.yaml" > "$HERE/rendered-$rel.yaml" || { bad "helm template $rel"; exit 1; }
  K -n "$NS" apply -f "$HERE/rendered-$rel.yaml" >/dev/null || { bad "apply $rel"; exit 1; }
done
ok "rendered and applied srv, srv0, cli from chart 0.10.0"

# Intruder: a plain pod with no seagit.io/instance label.
K -n "$NS" run intruder --image=docker.io/library/python:3.12-slim --image-pull-policy=IfNotPresent \
  --restart=Never -- python -m http.server 8080 >/dev/null
K -n "$NS" wait --for=condition=Ready pod/intruder --timeout=180s >/dev/null || bad "intruder ready"
for d in srv srv0 cli; do
  K -n "$NS" rollout status deployment/"$d" --timeout=180s >/dev/null || bad "rollout $d"
done

echo "== policy objects"
pols=$(K -n "$NS" get networkpolicy -o name | sort | tr '\n' ' ')
echo "   $pols"
if echo "$pols" | grep -q "networkpolicy.networking.k8s.io/srv-network-access" && \
   echo "$pols" | grep -q "networkpolicy.networking.k8s.io/cli-network-access" && \
   ! echo "$pols" | grep -q "srv0-network-access"; then
  ok "srv and cli have a NetworkPolicy; srv0 (default) has none"
else
  bad "policy objects are not as expected"
fi

echo "== pod labels"
srv_lbl=$(K -n "$NS" get pods -l seagit.io/instance=srv-inst -o name | wc -l | tr -d ' ')
cli_lbl=$(K -n "$NS" get pods -l seagit.io/instance=cli-inst -o name | wc -l | tr -d ' ')
intr_lbl=$(K -n "$NS" get pod intruder -o jsonpath='{.metadata.labels.seagit\.io/instance}')
[ "$srv_lbl" = "1" ] && [ "$cli_lbl" = "1" ] && [ -z "$intr_lbl" ] && ok "instance labels on the pods (srv, cli) and not on the intruder" || bad "labels srv=$srv_lbl cli=$cli_lbl intruder=$intr_lbl"

echo "== readiness probe passes through the policy (kubelet traffic)"
ready=$(K -n "$NS" get pods -l app.kubernetes.io/instance=srv -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}')
[ "$ready" = "True" ] && ok "srv pod is Ready under an ingress policy (probe allowed)" || bad "srv not Ready under policy: '$ready'"

# http check from inside a pod. Prints 200 or ERR.
probe() { # pod url
  K -n "$NS" exec "$1" -- python -c "
import urllib.request
try:
    print(urllib.request.urlopen('$2', timeout=4).status)
except Exception as e:
    print('ERR', type(e).__name__)
" 2>/dev/null | tail -1
}
pod_of() { K -n "$NS" get pods -l "$1" -o jsonpath='{.items[0].metadata.name}'; }
CLI_POD=$(pod_of app.kubernetes.io/instance=cli)
SRV0_POD=$(pod_of app.kubernetes.io/instance=srv0)

echo "== ingress"
r=$(probe intruder http://srv.$NS.svc.cluster.local:8080/)
echo "   intruder -> srv: $r"
if [ "$r" = "200" ]; then bad "intruder reached srv (should be denied)"; else ok "intruder (no label) is denied by srv"; fi
r=$(probe "$CLI_POD" http://srv.$NS.svc.cluster.local:8080/)
echo "   cli -> srv: $r"
[ "$r" = "200" ] && ok "cli (picked peer) reaches srv" || bad "cli could not reach srv: $r"

echo "== default app (no policy) stays open"
r=$(probe intruder http://srv0.$NS.svc.cluster.local:8080/)
echo "   intruder -> srv0: $r"
[ "$r" = "200" ] && ok "srv0 without rules is reachable from any pod" || bad "srv0 unexpectedly closed: $r"

echo "== egress"
r=$(probe "$CLI_POD" http://srv0.$NS.svc.cluster.local:8080/)
echo "   cli -> srv0 (not picked): $r"
[ "$r" != "200" ] && ok "cli cannot reach srv0 (not picked in egress)" || bad "cli reached a non-picked app"

echo "== name lookup always open under restricted egress"
r=$(K -n "$NS" exec "$CLI_POD" -- python -c "import socket;print(socket.gethostbyname('srv.$NS.svc.cluster.local'))" 2>/dev/null | tail -1)
echo "   cli resolves srv: $r"
[ -n "$r" ] && [ "$r" != "" ] && echo "$r" | grep -q '^[0-9]' && ok "DNS works from a restricted-egress pod" || bad "DNS failed: $r"

echo "== after: namespace access (read only)"
K -n access get pods -o name 2>/dev/null | sort > "$HERE/access-after.txt"
K -n access get networkpolicy -o name 2>/dev/null | sort > "$HERE/access-netpol-after.txt"
if diff -q "$HERE/access-before.txt" "$HERE/access-after.txt" >/dev/null && \
   diff -q "$HERE/access-netpol-before.txt" "$HERE/access-netpol-after.txt" >/dev/null; then
  ok "namespace access unchanged (pods and policies)"
else
  bad "namespace access changed during the run"
fi

echo "== result: $PASS passed, $FAIL failed"
[ "$FAIL" = "0" ]
