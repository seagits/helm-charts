#!/bin/bash
# Render tests for sg-agent-studio. Run from anywhere: bash charts/sg-agent-studio/tests/render_test.sh
set -euo pipefail
CHART="$(cd "$(dirname "$0")/.." && pwd)"
fail=0
ok()  { echo "PASS $1"; }
bad() { echo "FAIL $1"; fail=1; }
render() { helm template t "$CHART" --namespace ns1 "$@"; }

helm lint "$CHART" --set auth.mode=password --set ingress.host=s.example.com >/dev/null && ok "helm lint (password)" || bad "helm lint"

# 1. The studio refuses to render without sign-in (not even briefly).
if render >/dev/null 2>&1; then bad "renders with no auth.mode"; else ok "no auth.mode -> render fails"; fi
if render --set auth.mode=bogus >/dev/null 2>&1; then bad "renders with bogus auth.mode"; else ok "bogus auth.mode -> render fails"; fi
if render --set auth.mode=proxy --set ingress.host=s.example.com >/dev/null 2>&1; then bad "proxy without annotations renders"; else ok "proxy without annotations -> render fails"; fi

# 2. Proxy mode: the Ingress keeps pointing at the studio and carries the Auth Proxy annotations.
ANN='["nginx.ingress.kubernetes.io/auth-url: '"'"'https://a.example.com/oauth2/auth'"'"'"]'
if render --set auth.mode=proxy --set ingress.host=s.example.com >/dev/null 2>&1; then bad "proxy without authAnnotations renders"; else ok "proxy without authAnnotations -> render fails"; fi
out=$(render --set auth.mode=proxy --set-json "auth.authAnnotations=$ANN" --set auth.trustedProxyCidrs=10.244.0.0/16 --set ingress.host=s.example.com)
echo "$out" | awk '/kind: Ingress/,0' | grep -q 'name: t-sg-agent-studio' && ok "proxy Ingress backend = studio" || bad "proxy backend"
echo "$out" | grep -q 'nginx.ingress.kubernetes.io/auth-url: https://a.example.com/oauth2/auth' && ok "proxy Ingress carries auth-url (quotes stripped)" || bad "auth-url annotation"

# 3. Password mode: Ingress to the studio Service.
out=$(render --set auth.mode=password --set ingress.host=s.example.com)
echo "$out" | awk '/kind: Ingress/,0' | grep -q 'name: t-sg-agent-studio' && ok "password Ingress backend = studio" || bad "password backend"

# 4. No Ingress when disabled (still needs auth.mode to render).
out=$(render --set auth.mode=password --set ingress.enabled=false)
if echo "$out" | grep -q 'kind: Ingress'; then bad "ingress rendered when disabled"; else ok "ingress.enabled=false -> no Ingress"; fi

# 5. Studio pod security: non-root, no privilege escalation, read-only root, all caps dropped, RuntimeDefault, token mounted only for the studio SA.
out=$(render --set auth.mode=password --set ingress.host=s.example.com)
for pat in 'runAsNonRoot: true' 'allowPrivilegeEscalation: false' 'readOnlyRootFilesystem: true' 'drop: \["ALL"\]' 'type: RuntimeDefault'; do
  echo "$out" | grep -q "$pat" && ok "studio pod: $pat" || bad "studio pod missing $pat"
done

# 6. Step ServiceAccount: no token. Studio ServiceAccount: token + IRSA annotation when set.
out=$(render --set auth.mode=password --set ingress.host=s.example.com --set serviceAccount.roleArn=arn:aws:iam::123456789012:role/x)
echo "$out" | awk '/name: t-sg-agent-studio-step$/,/^---/' | grep -q 'automountServiceAccountToken: false' && ok "step SA has no token" || bad "step SA token"
echo "$out" | grep -q 'eks.amazonaws.com/role-arn: "arn:aws:iam::123456789012:role/x"' && ok "studio SA IRSA annotation" || bad "IRSA annotation"

# 7. Role: only jobs, pods, pods/log, in the step namespace.
echo "$out" | awk '/kind: Role$/,/^---/' | grep -q 'namespace: ns1' && ok "Role in step namespace (release ns by default)" || bad "Role namespace"
rules=$(echo "$out" | awk '/kind: Role$/,/^---/')
for r in '"jobs"' '"pods"' '"pods/log"'; do echo "$rules" | grep -q "$r" && ok "Role has $r" || bad "Role lacks $r"; done
if echo "$rules" | grep -Eq 'secrets|configmaps|\*|exec|serviceaccounts'; then bad "Role too broad"; else ok "Role has no secrets/exec/wildcards"; fi

# 8. NetworkPolicy: step pods only, ingress denied, egress to kube-dns only.
np=$(echo "$out" | awk '/kind: NetworkPolicy/,/^---/')
echo "$np" | grep -q 'app.kubernetes.io/component: step' && ok "policy selects step pods" || bad "policy selector"
echo "$np" | grep -q 'ingress: \[\]' && ok "ingress denied" || bad "ingress not denied"
if echo "$np" | grep -q 'ipBlock\|cidr:'; then bad "egress has ipBlock (would allow internet/private ranges)"; else ok "egress has no ipBlock"; fi
echo "$np" | grep -q 'kubernetes.io/metadata.name: "kube-system"' && ok "DNS namespace kube-system" || bad "DNS namespace"

# 9. Node placement applies to the studio pod.
out=$(render --set auth.mode=password --set ingress.host=s.example.com --set-json 'nodeSelector={"seagit.io/pool":"builds"}' --set-json 'tolerations=[{"key":"builds","operator":"Exists"}]')
echo "$out" | grep -q 'seagit.io/pool: builds' && ok "nodeSelector on studio pod" || bad "nodeSelector"
echo "$out" | grep -q 'key: builds' && ok "toleration on studio pod" || bad "toleration"

# 10. Step namespace override moves the Role and steps SA.
out=$(render --set auth.mode=password --set ingress.host=s.example.com --set steps.namespace=other-steps)
echo "$out" | grep -q 'namespace: other-steps' && ok "steps.namespace override" || bad "steps.namespace"

# 11. Internet for Python steps: off by default (DNS only); on = TCP 443 to public addresses, with the
# private ranges, link-local (metadata) and loopback excepted. Never the API or DNS-less paths.
np_off=$(render --set auth.mode=password --set ingress.host=s.example.com | awk '/kind: NetworkPolicy/,/^---/')
if echo "$np_off" | grep -q '0.0.0.0/0'; then bad "internet open by default"; else ok "steps: internet off by default"; fi
np_on=$(render --set auth.mode=password --set ingress.host=s.example.com --set steps.allowInternet=true | awk '/kind: NetworkPolicy/,/^---/')
echo "$np_on" | grep -q 'cidr: 0.0.0.0/0' && ok "steps: internet on -> public ipBlock" || bad "internet on: no ipBlock"
for r in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 169.254.0.0/16 127.0.0.0/8; do
  echo "$np_on" | grep -q -- "- $r" && ok "steps: internet on excepts $r" || bad "internet on misses except $r"
done
echo "$np_on" | awk '/cidr: 0.0.0.0\/0/,0' | grep -q 'port: 443' && ok "steps: internet on is TCP 443 only" || bad "internet port"

# 12. Single writer: one replica, Recreate.
out=$(render --set auth.mode=password --set ingress.host=s.example.com --set replicaCount=5)
echo "$out" | grep -q '  replicas: 1' && ok "replicas fixed at 1 (replicaCount ignored)" || bad "replicas"
echo "$out" | grep -q 'type: Recreate' && ok "strategy Recreate" || bad "strategy"

# 13. The candidate route: the Ingress sends /v1/candidates to a Service with no pods, never to the studio.
out=$(render --set auth.mode=password --set ingress.host=s.example.com)
echo "$out" | awk '/kind: Ingress/,0' | grep -B1 -A6 'path: /v1/candidates' | grep -q 'no-candidates' && ok "Ingress: /v1/candidates -> no-candidates" || bad "candidate route"
echo "$out" | awk '/kind: Ingress/,0' | grep -A5 'path: /v1/candidates' | grep -q 'name: t-sg-agent-studio$' && bad "candidate route reaches the studio" || ok "candidate route never reaches the studio"
out=$(render --set auth.mode=proxy --set-json "auth.authAnnotations=$ANN" --set auth.trustedProxyCidrs=10.244.0.0/16 --set ingress.host=s.example.com)
echo "$out" | awk '/kind: Ingress/,0' | grep -A5 'path: /v1/candidates' | grep -q 'no-candidates' && ok "proxy: candidate route still denied" || bad "proxy candidate route"

# 14. Evals gate: the candidate base URL is set only with a gate; the gate values are validated.
out=$(render --set auth.mode=password --set ingress.host=s.example.com)
echo "$out" | grep -q 'name: STUDIO_CANDIDATE_BASE_URL' && echo "$out" | grep -A1 'name: STUDIO_CANDIDATE_BASE_URL' | grep -q 'value: ""' && ok "gate off: no candidate URL" || bad "gate off candidate URL"
out=$(render --set auth.mode=password --set ingress.host=s.example.com --set studio.evalsGate=warn --set studio.evalsUrl=http://ev.svc.cluster.local:8080 --set studio.evalsSuite=support)
echo "$out" | grep -A1 'name: STUDIO_CANDIDATE_BASE_URL' | grep -q 'http://t-sg-agent-studio.ns1.svc.cluster.local' && ok "gate on: candidate URL is the in-cluster base" || bad "gate on candidate URL"
echo "$out" | grep -A1 'name: EVALS_SUITE' | grep -q 'support' && ok "EVALS_SUITE rendered" || bad "EVALS_SUITE"
if render --set auth.mode=password --set ingress.host=s.example.com --set studio.evalsGate=warn >/dev/null 2>&1; then bad "gate without evals URL renders"; else ok "gate without evals URL -> render fails"; fi
if render --set auth.mode=password --set ingress.host=s.example.com --set studio.evalsGate=maybe >/dev/null 2>&1; then bad "bad gate value renders"; else ok "bad gate value -> render fails"; fi
if render --set auth.mode=proxy --set-json "auth.authAnnotations=$ANN" --set ingress.host=s.example.com >/dev/null 2>&1; then bad "proxy without trusted CIDRs renders"; else ok "proxy without trusted CIDRs -> render fails"; fi
out=$(render --set auth.mode=proxy --set-json "auth.authAnnotations=$ANN" --set auth.trustedProxyCidrs=10.244.0.0/16 --set ingress.host=s.example.com)
echo "$out" | grep -A1 'name: STUDIO_TRUSTED_PROXY_CIDRS' | grep -q '10.244.0.0/16' && ok "STUDIO_TRUSTED_PROXY_CIDRS rendered" || bad "trusted CIDRs env"

# 15. The platform sends the Auth Proxy attach as JSON text; the chart reads it as a list.
out=$(render -f "$CHART/tests/proxy_json_annotations.values.yaml")
echo "$out" | grep -q 'nginx.ingress.kubernetes.io/auth-url: https://a.example.com/oauth2/auth' && ok "JSON-text annotations render as annotations" || bad "JSON-text annotations"

# 16. Step Jobs run as this studio's own service account, passed to the app by name.
out=$(render --set auth.mode=password --set ingress.host=s.example.com)
echo "$out" | grep -A1 'name: STEP_SERVICE_ACCOUNT' | grep -q 't-sg-agent-studio-step' && ok "step service account is per studio and passed to the app" || bad "step service account default"
echo "$out" | grep -A1 'name: STEP_INSTANCE' | grep -q '"t"' && ok "step instance passed to the app" || bad "step instance"

# 17. Owner label on every object when the platform sets seagit.deploymentId (destroy deletes by it).
out=$(render --set auth.mode=password --set ingress.host=s.example.com --set seagit.deploymentId=dep123)
kinds=$(echo "$out" | grep -c "^kind:")
labelled=$(echo "$out" | grep -c 'seagit.io/deployment: "dep123"')
[ "$kinds" -gt 0 ] && [ "$kinds" -eq "$labelled" ] && ok "owner label on all $kinds objects" || bad "owner label: $labelled of $kinds objects"
out=$(render --set auth.mode=password --set ingress.host=s.example.com)
echo "$out" | grep -q "seagit.io/deployment" && bad "owner label appears without a deployment id" || ok "no owner label without a deployment id"

# 18. The Secret is optional: a stack with no Evals, no sign-in password yet must still start.
out=$(render --set auth.mode=password --set ingress.host=s.example.com --set existingSecret=sec-studio)
echo "$out" | grep -A3 "secretRef:" | grep -q "optional: true" && ok "envFrom Secret is optional" || bad "envFrom Secret is required"

# 19. A startup probe covers the table wait (10 minutes): no restart while the studio waits.
echo "$out" | grep -q "startupProbe:" && ok "startup probe present" || bad "startup probe missing"
echo "$out" | grep -A6 "startupProbe:" | grep -q "failureThreshold: 60" && ok "startup budget 60 x 10 s" || bad "startup budget"

# 20. The 0.1.6 images (studio and steps).
echo "$out" | grep -q "sg-agent-studio:0.1.6" && ok "studio image 0.1.6" || bad "studio image tag"
echo "$out" | grep -q "sg-agent-studio-step:0.1.6" && ok "step image 0.1.6" || bad "step image tag"

# 21. Probes: liveness and startup use /healthz; only readiness uses /readyz.
out=$(render --set auth.mode=password --set ingress.host=s.example.com)
live=$(echo "$out" | awk '/livenessProbe:/,/initialDelaySeconds|periodSeconds/' | grep "path:" | head -1 | tr -d ' ')
ready=$(echo "$out" | awk '/readinessProbe:/,/periodSeconds/' | grep "path:" | head -1 | tr -d ' ')
[ "$live" = "path:/healthz" ] && ok "liveness uses /healthz" || bad "liveness path: $live"
[ "$ready" = "path:/readyz" ] && ok "readiness uses /readyz" || bad "readiness path: $ready"
echo "$out" | awk '/startupProbe:/,/readinessProbe:/' | grep -q "path: /healthz" && ok "startup uses /healthz" || bad "startup path"
echo "$out" | grep -A2 "requests:" | grep -q "cpu: 100m" && ok "studio requests 100m CPU" || bad "studio CPU request"

# DNS: external-dns publishes the per-cluster name only, never the app's own name.
out=$(render --set auth.mode=password --set ingress.host=s.example.com --set ingress.leafHost=s-c1.example.com)
echo "$out" | grep -q "external-dns.alpha.kubernetes.io/hostname: s-c1.example.com" && ok "external-dns gets the per-cluster name" || bad "external-dns hostname"
echo "$out" | grep -q "ingress-hostname-source: annotation-only" && ok "external-dns ignores the ingress host" || bad "external-dns source"

# 22. Search my documents: RAG_SOURCES is passed through; no RAG stack means an empty value, and the chart
#     never requires a key (the keys come from the optional existingSecret, as RAG_KEY_<ID>).
out=$(render --set auth.mode=password --set ingress.host=s.example.com)
echo "$out" | grep -A1 "name: RAG_SOURCES" | grep -q 'value: ""' && ok "no RAG stack: RAG_SOURCES empty" || bad "RAG_SOURCES empty by default"
echo "$out" | grep -q "RAG_KEY" && bad "chart names a RAG key by default" || ok "no RAG key named by default"
rag_values=$(mktemp)
cat > "$rag_values" <<'YAML'
studio:
  ragSources: '[{"id":"docs","label":"My documents","url":"http://rag.svc.cluster.local:8000"}]'
YAML
out=$(render --set auth.mode=password --set ingress.host=s.example.com -f "$rag_values")
echo "$out" | grep -A1 "name: RAG_SOURCES" | grep -qF 'value: "[{\"id\":\"docs\",\"label\":\"My documents\",\"url\":\"http://rag.svc.cluster.local:8000\"}]"' \
  && ok "one RAG source passed as JSON text" || bad "RAG_SOURCES value"
echo "$out" | grep -q "secretKeyRef" && bad "chart adds a secretKeyRef" || ok "chart adds no secretKeyRef (keys come from existingSecret)"
out_secret=$(render --set auth.mode=password --set ingress.host=s.example.com -f "$rag_values" --set existingSecret=studio-secrets)
echo "$out_secret" | grep -A3 "secretRef:" | grep -q "optional: true" && ok "keys Secret still optional with a source" || bad "keys Secret required"
rm -f "$rag_values"

exit $fail
