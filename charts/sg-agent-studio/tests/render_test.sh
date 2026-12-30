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
# The Auth Proxy addresses the studio checks sessions with (the platform fills them from the Auth Proxy stack).
PROXY_URLS=(--set auth.checkUrl=http://auth.svc.cluster.local:4180/oauth2/auth --set auth.signinUrl=https://a.example.com/oauth2/start --set auth.signoutUrl=https://a.example.com/oauth2/sign_out)
if render --set auth.mode=proxy --set ingress.host=s.example.com >/dev/null 2>&1; then bad "proxy without auth URLs renders"; else ok "proxy without auth URLs -> render fails"; fi
out=$(render --set auth.mode=proxy "${PROXY_URLS[@]}" --set ingress.host=s.example.com)
echo "$out" | awk '/kind: Ingress/,0' | grep -q 'name: t-sg-agent-studio' && ok "proxy Ingress backend = studio" || bad "proxy backend"
echo "$out" | grep -q 'auth-url\|auth-signin' && bad "proxy studio Ingress carries auth annotations" || ok "proxy studio Ingress carries no auth annotations (checked by the studio)"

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
out=$(render --set auth.mode=proxy "${PROXY_URLS[@]}" --set ingress.host=s.example.com)
echo "$out" | awk '/kind: Ingress/,0' | grep -A5 'path: /v1/candidates' | grep -q 'no-candidates' && ok "proxy: candidate route still denied" || bad "proxy candidate route"

# 14. Evals gate: the candidate base URL is set only with a gate; the gate values are validated.
out=$(render --set auth.mode=password --set ingress.host=s.example.com)
echo "$out" | grep -q 'name: STUDIO_CANDIDATE_BASE_URL' && echo "$out" | grep -A1 'name: STUDIO_CANDIDATE_BASE_URL' | grep -q 'value: ""' && ok "gate off: no candidate URL" || bad "gate off candidate URL"
out=$(render --set auth.mode=password --set ingress.host=s.example.com --set studio.evalsGate=warn --set studio.evalsUrl=http://ev.svc.cluster.local:8080 --set studio.evalsSuite=support)
echo "$out" | grep -A1 'name: STUDIO_CANDIDATE_BASE_URL' | grep -q 'http://t-sg-agent-studio.ns1.svc.cluster.local' && ok "gate on: candidate URL is the in-cluster base" || bad "gate on candidate URL"
echo "$out" | grep -A1 'name: EVALS_SUITE' | grep -q 'support' && ok "EVALS_SUITE rendered" || bad "EVALS_SUITE"
if render --set auth.mode=password --set ingress.host=s.example.com --set studio.evalsGate=warn >/dev/null 2>&1; then bad "gate without evals URL renders"; else ok "gate without evals URL -> render fails"; fi
if render --set auth.mode=password --set ingress.host=s.example.com --set studio.evalsGate=maybe >/dev/null 2>&1; then bad "bad gate value renders"; else ok "bad gate value -> render fails"; fi
if render --set auth.mode=proxy --set auth.checkUrl=http://x.svc --set auth.signinUrl=https://x.example.com/start --set ingress.host=s.example.com >/dev/null 2>&1; then bad "proxy without signoutUrl renders"; else ok "proxy without signoutUrl -> render fails"; fi
out=$(render --set auth.mode=proxy "${PROXY_URLS[@]}" --set ingress.host=s.example.com)
echo "$out" | grep -A1 'name: AUTH_CHECK_URL' | grep -q 'http://auth.svc.cluster.local:4180/oauth2/auth' && ok "AUTH_CHECK_URL rendered" || bad "AUTH_CHECK_URL"
if echo "$out" | grep -q STUDIO_TRUSTED_PROXY_CIDRS; then bad "trusted-proxy CIDR env still rendered"; else ok "no trusted-proxy CIDR env (no identity header trust)"; fi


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

# 20. The 0.1.12 images (studio and steps).
echo "$out" | grep -q "sg-agent-studio:0.1.12" && ok "studio image 0.1.12" || bad "studio image tag"
echo "$out" | grep -q "sg-agent-studio-step:0.1.12" && ok "step image 0.1.12" || bad "step image tag"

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

# 22. The agent API (ACCESS.md): a second Ingress for /v1/agents on the agent-api port, never behind the Auth
# Proxy, in both sign-in modes. Checked per Ingress document, not on the whole output.
docs() { awk 'BEGIN{RS="\n---\n"} /kind: Ingress/' ; }
ingress_count() { echo "$1" | docs | grep -c '^kind: Ingress$'; }
PROXY_ARGS=(--set auth.mode=proxy "${PROXY_URLS[@]}" --set ingress.host=s.example.com --set ingress.leafHost=s-c1.example.com --set ingress.tlsSecret=tls-x)
PW_ARGS=(--set auth.mode=password --set ingress.host=s.example.com --set ingress.leafHost=s-c1.example.com --set ingress.tlsSecret=tls-x)
for mode in proxy password; do
  if [ $mode = proxy ]; then args=("${PROXY_ARGS[@]}"); else args=("${PW_ARGS[@]}"); fi
  out=$(render "${args[@]}")
  [ "$(ingress_count "$out")" -eq 3 ] && ok "$mode: three Ingresses (studio, agent API, deploy)" || bad "$mode: Ingress count"
  agent=$(echo "$out" | docs | awk '/name: t-sg-agent-studio-agent-api$/{f=1} f')
  echo "$agent" | grep -q 'path: /v1/agents$' && ok "$mode: agent Ingress serves /v1/agents" || bad "$mode: agent path"
  echo "$agent" | grep -q 'name: agent-api' && ok "$mode: agent Ingress -> agent-api port" || bad "$mode: agent port"
  echo "$agent" | grep -q 'auth-url\|auth-signin\|auth-response' && bad "$mode: agent Ingress has Auth Proxy annotations" || ok "$mode: agent Ingress has no Auth Proxy annotations"
  echo "$agent" | grep -q '/v1/candidates' && bad "$mode: agent Ingress exposes /v1/candidates" || ok "$mode: agent Ingress does not list /v1/candidates"
  echo "$agent" | grep -q 'proxy-body-size: 64k' && ok "$mode: agent body limit 64k" || bad "$mode: agent body limit"
  echo "$agent" | grep -q 'proxy-read-timeout: "130"' && ok "$mode: agent read timeout 130 s" || bad "$mode: agent timeout"
  echo "$agent" | grep -q 'tls:' && ok "$mode: agent Ingress has TLS" || bad "$mode: agent TLS"
  # Every Ingress carries the external-dns marks (a missing mark sent browsers to the wrong place).
  marked=$(echo "$out" | docs | grep -c 'external-dns.alpha.kubernetes.io/hostname: s-c1.example.com')
  src=$(echo "$out" | docs | grep -c 'ingress-hostname-source: annotation-only')
  ttl=$(echo "$out" | docs | grep -c 'external-dns.alpha.kubernetes.io/ttl: "60"')
  [ "$marked" -eq 3 ] && [ "$src" -eq 3 ] && [ "$ttl" -eq 3 ] && ok "$mode: every Ingress has the external-dns marks" || bad "$mode: external-dns marks on $marked/$src/$ttl of 3 Ingresses"
  echo "$out" | docs | awk '/name: t-sg-agent-studio$/{f=1} /name: t-sg-agent-studio-agent-api$/{f=0} f' | grep -q 'proxy-read-timeout: "130"' && ok "$mode: studio Ingress read timeout 130 s" || bad "$mode: studio timeout"
  echo "$out" | docs | awk '/name: t-sg-agent-studio$/{f=1} /name: t-sg-agent-studio-agent-api$/{f=0} f' | grep -q 'proxy-buffer-size: 16k' && ok "$mode: studio Ingress has room for a renewed sign-in" || bad "$mode: studio buffer"
done
# The studio Ingress keeps the Auth Proxy annotations in proxy mode, and has none in password mode.
out=$(render "${PROXY_ARGS[@]}")
echo "$out" | docs | awk '/name: t-sg-agent-studio$/{f=1} /name: t-sg-agent-studio-agent-api$/{f=0} f' | grep -q 'auth-url' && bad "proxy: studio Ingress has auth-url" || ok "proxy: studio Ingress has no auth-url"
out=$(render "${PW_ARGS[@]}")
echo "$out" | grep -q 'auth-url' && bad "password: an auth annotation was rendered" || ok "password: no auth annotations"

# 23. Service and container ports: the agent API listener on 8081, exposed as port agent-api on the Service.
out=$(render "${PW_ARGS[@]}")
echo "$out" | grep -B1 "containerPort: 8081" | grep -q "name: agent-api" && ok "container port agent-api 8081" || bad "container port 8081"
echo "$out" | awk '/kind: Service/{f=1} /kind: Deployment/{f=0} f' | grep -q 'targetPort: agent-api' && ok "Service agent-api -> 8081" || bad "Service agent-api port"
echo "$out" | grep -A1 'name: AGENT_API_PORT' | grep -q 'value: "8081"' && ok "AGENT_API_PORT=8081" || bad "AGENT_API_PORT"
echo "$out" | grep -A1 'name: STUDIO_PUBLIC_URL' | grep -q 'value: "https://s.example.com"' && ok "STUDIO_PUBLIC_URL defaults to https://host" || bad "STUDIO_PUBLIC_URL default"
out2=$(render "${PW_ARGS[@]}" --set studio.publicUrl=https://agents.example.com)
echo "$out2" | grep -A1 'name: STUDIO_PUBLIC_URL' | grep -q 'value: "https://agents.example.com"' && ok "STUDIO_PUBLIC_URL override" || bad "STUDIO_PUBLIC_URL override"

# 24. Builder groups: passed to the studio in proxy mode; empty by default; refused in password mode.
out=$(render "${PROXY_ARGS[@]}" --set "auth.builderGroups=studio-builders\\,ops")
echo "$out" | grep -A1 'name: STUDIO_BUILDER_GROUPS' | grep -q 'value: "studio-builders,ops"' && ok "STUDIO_BUILDER_GROUPS rendered" || bad "STUDIO_BUILDER_GROUPS"
out=$(render "${PROXY_ARGS[@]}")
echo "$out" | grep -A1 'name: STUDIO_BUILDER_GROUPS' | grep -q 'value: ""' && ok "builder groups empty by default" || bad "builder groups default"
if render "${PW_ARGS[@]}" --set auth.builderGroups=ops >/dev/null 2>&1; then bad "builder groups in password mode render"; else ok "builder groups in password mode -> render fails"; fi
# The builder groups never reach an Ingress (auth-url carries no allowed_groups).
out=$(render "${PROXY_ARGS[@]}" --set auth.builderGroups=studio-builders)
echo "$out" | docs | grep -q 'allowed_groups\|studio-builders' && bad "builder groups leak into an Ingress" || ok "builder groups never in an Ingress"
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

# 25. Release 0.1.5: the new studio settings and the public deploy path (AGENT-AS-CODE 5.2).
out=$(render "${PW_ARGS[@]}")
echo "$out" | grep -q 'helm.sh/chart: sg-agent-studio-0.1.14' && ok "chart 0.1.14" || bad "chart version 0.1.14"
echo "$out" | grep -A1 'name: RUN_TTL_DAYS' | grep -q 'value: "30"' && ok "run retention default 30 days (RUN_TTL_DAYS)" || bad "run retention default"
echo "$out" | grep -A1 'name: CHAT_RETENTION_DAYS' | grep -q 'value: "90"' && ok "chat retention default 90 days" || bad "chat retention default"
echo "$out" | grep -A1 'name: SKILL_SOURCE_HOSTS' | grep -q 'value: "api.github.com"' && ok "skill source hosts default" || bad "skill source default"
echo "$out" | grep -A1 'name: MODELS_WITHOUT_TOOLS' | grep -q 'value: ""' && ok "models without tools empty by default" || bad "models without tools default"
echo "$out" | grep -A1 'name: STUDIO_TOOL_HOSTS' | grep -q 'value: ""' && ok "API tools off by default (no tool hosts)" || bad "tool hosts default"
# STUDIO_SECRETS_KEY is not a chart value: it arrives through the optional platform Secret (envFrom).
echo "$out" | grep -q 'STUDIO_SECRETS_KEY' && bad "STUDIO_SECRETS_KEY must not be set in the chart" || ok "STUDIO_SECRETS_KEY comes from the platform Secret only"
out_s=$(render "${PW_ARGS[@]}" --set existingSecret=sec-studio)
echo "$out_s" | grep -A3 'envFrom:' | grep -q 'name: "sec-studio"' && ok "envFrom carries the platform Secret" || bad "envFrom Secret"
echo "$out_s" | grep -A3 'envFrom:' | grep -q 'optional: true' && ok "platform Secret (with STUDIO_SECRETS_KEY) is optional" || bad "platform Secret optional"
TH=$(mktemp "${TMPDIR:-/tmp}/th.XXXXXX.yaml")
printf 'auth:\n  mode: password\ningress:\n  host: s.example.com\nstudio:\n  toolHosts: "api.example.com\\n *.shop.example.com, cluster:billing.shop.svc.cluster.local"\n  chatRetentionDays: 0\n' > "$TH"
out=$(render -f "$TH")
rm -f "$TH"
echo "$out" | grep -A1 'name: STUDIO_TOOL_HOSTS' | grep -q 'value: "api.example.com,\*.shop.example.com,cluster:billing.shop.svc.cluster.local"' && ok "tool hosts: lines and spaces become commas" || bad "tool hosts normalised"
echo "$out" | grep -A1 'name: CHAT_RETENTION_DAYS' | grep -q 'value: "0"' && ok "chat retention 0 = keep" || bad "chat retention 0"
# /v1/deploy (AGENT-AS-CODE 5.2): its own Ingress, on the studio listener (port http), never behind the Auth
# Proxy, 1 MB body, a read timeout long enough for a publish (the golden check runs inside the request).
PUB=$(render "${PW_ARGS[@]}" --set studio.publishCheck=evals)
echo "$PUB" | grep -A1 'name: PUBLISH_CHECK' | grep -q 'value: "evals"' && ok "PUBLISH_CHECK from the chart value" || bad "PUBLISH_CHECK value"
echo "$out" | grep -A1 'name: PUBLISH_CHECK' | grep -q 'value: "golden"' && ok "PUBLISH_CHECK default golden" || bad "PUBLISH_CHECK default"
for mode in password proxy; do
  if [ $mode = proxy ]; then args=("${PROXY_ARGS[@]}"); else args=("${PW_ARGS[@]}"); fi
  out=$(render "${args[@]}")
  dep=$(echo "$out" | docs | awk '/name: t-sg-agent-studio-deploy$/{f=1} f')
  echo "$dep" | grep -q 'path: /v1/deploy$' && ok "$mode: /v1/deploy Ingress exists" || bad "$mode: deploy Ingress"
  echo "$dep" | grep -A8 'backend:' | grep -q 'name: http$' && ok "$mode: /v1/deploy -> studio listener (port http)" || bad "$mode: deploy port"
  echo "$dep" | grep -q 'agent-api' && bad "$mode: /v1/deploy on the agent listener" || ok "$mode: /v1/deploy not on the agent listener"
  echo "$dep" | grep -q 'auth-url\|auth-signin\|auth-response' && bad "$mode: /v1/deploy has auth annotations" || ok "$mode: /v1/deploy has no auth annotations"
  echo "$dep" | grep -q 'proxy-body-size: 1m' && ok "$mode: /v1/deploy body 1 MB" || bad "$mode: deploy body"
  echo "$dep" | grep -q 'proxy-read-timeout: "600"' && ok "$mode: /v1/deploy read timeout 600 s" || bad "$mode: deploy timeout"
  echo "$dep" | grep -q 'external-dns.alpha.kubernetes.io/hostname: s-c1.example.com' && ok "$mode: /v1/deploy has external-dns mark" || bad "$mode: deploy external-dns"
  agent=$(echo "$out" | docs | awk '/name: t-sg-agent-studio-agent-api$/{f=1} /name: t-sg-agent-studio-deploy$/{exit} f')
  echo "$agent" | grep -q '/v1/deploy' && bad "$mode: /v1/deploy still on the agent Ingress" || ok "$mode: agent Ingress has no /v1/deploy"
  studio=$(echo "$out" | docs | awk '/name: t-sg-agent-studio-agent-api$/{exit} {print}')
  echo "$studio" | grep -q '/v1/deploy' && bad "$mode: /v1/deploy on the studio UI Ingress" || ok "$mode: /v1/deploy not on the studio UI Ingress"
  n=$(echo "$out" | grep -c '^kind: Ingress$'); [ "$n" -eq 3 ] && ok "$mode: three Ingresses" || bad "$mode: Ingress count $n"
done

# The studio UI Ingress answers a renewed Auth Proxy session: 16k buffers (the 4k default gave 502).
out=$(render "${PROXY_ARGS[@]}")
echo "$out" | docs | awk '/name: t-sg-agent-studio-agent-api$/{exit} {print}' | grep -q 'proxy-buffer-size: "\?16k"\?' && ok "studio Ingress buffer 16k" || bad "studio Ingress buffer"
# The table mode defaults to existing, as the code does: a chart installed without it never tries to create a table.
out=$(render "${PW_ARGS[@]}")
echo "$out" | grep -A1 'name: STUDIO_TABLE_MODE' | grep -q 'value: "existing"' && ok "table mode defaults to existing" || bad "table mode default"
# The release images: studio and step at 0.1.12; the mlflow experiment name is set.
echo "$out" | grep -q "sg-agent-studio:0.1.12" && ok "studio image 0.1.12" || bad "studio image 0.1.12"
echo "$out" | grep -q "sg-agent-studio-step:0.1.12" && ok "step image 0.1.12" || bad "step image 0.1.12"
echo "$out" | grep -A1 'name: MLFLOW_EXPERIMENT_NAME' | grep -q 'value: "agent-studio"' && ok "mlflow experiment name" || bad "mlflow experiment name"
# Skill repositories through the Seagit GitHub App: off by default, on with the portal's https address and the stack id.
out=$(render "${PW_ARGS[@]}")
echo "$out" | grep -A1 'name: SEAGIT_PORTAL_URL' | grep -q 'value: ""' && ok "skill repositories off by default (portal)" || bad "portal default"
echo "$out" | grep -A1 'name: SEAGIT_STACK_ID' | grep -q 'value: ""' && ok "skill repositories off by default (stack id)" || bad "stack id default"
out=$(render "${PW_ARGS[@]}" --set platform.portalUrl=https://portal.example.com --set platform.stackId=6700000000000000000000aa)
echo "$out" | grep -A1 'name: SEAGIT_PORTAL_URL' | grep -q 'value: "https://portal.example.com"' && ok "portal address rendered" || bad "portal address"
echo "$out" | grep -A1 'name: SEAGIT_STACK_ID' | grep -q 'value: "6700000000000000000000aa"' && ok "stack id rendered" || bad "stack id"
if render "${PW_ARGS[@]}" --set platform.portalUrl=http://portal.example.com --set platform.stackId=x >/dev/null 2>&1; then bad "a plain http portal address renders"; else ok "plain http portal address -> render fails"; fi
if render "${PW_ARGS[@]}" --set platform.portalUrl=https://portal.example.com >/dev/null 2>&1; then bad "portal without stack id renders"; else ok "portal without stack id -> render fails"; fi
exit $fail
