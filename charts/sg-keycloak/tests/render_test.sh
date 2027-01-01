#!/bin/sh
# Renders the chart and checks the production rules. Needs helm. Run from anywhere.
set -eu
CHART="$(cd "$(dirname "$0")/.." && pwd)"
VALUES="$CHART/tests/values-ci.yaml"
OUT=$(mktemp)
trap 'rm -f "$OUT"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
pass() { echo "ok: $1"; }

helm template kc "$CHART" -f "$VALUES" --namespace kc > "$OUT" || fail "render with CI values"
pass "renders"

# Release names that YAML reads as booleans (on, off, yes, no, true) must still give valid labels.
for rn in off on yes no true; do
  helm template "$rn" "$CHART" -f "$VALUES" --namespace kc > "$OUT.$rn" || fail "render with release name $rn"
  grep -q "app.kubernetes.io/instance: \"$rn\"" "$OUT.$rn" || fail "release name $rn not quoted in labels"
  grep -q "^  name: \"$rn\"$" "$OUT.$rn" || fail "release name $rn not quoted as an object name"
  rm -f "$OUT.$rn"
done
pass "release names on/off/yes/no/true give valid labels and names"

grep -q 'start", "--optimized"' "$OUT" || fail "container args must be start --optimized"
grep -q 'start-dev' "$OUT" && fail "start-dev must never be rendered"
pass "optimized start, no start-dev"

grep -q 'KC_PROXY_HEADERS' "$OUT" || fail "proxy headers not set"
pass "proxy headers set"

grep -q 'path: /health/ready' "$OUT" || fail "readiness probe missing"
grep -q 'path: /health/live' "$OUT" || fail "liveness probe missing"
grep -q 'path: /health/started' "$OUT" || fail "startup probe missing"
grep -q 'port: management' "$OUT" || fail "probes must use the management port"
pass "probes on management port"

# The Service exposes only http (8080). The management port must not appear in any Service.
awk '/^kind: Service$/{svc=1} /^kind: /&&!/Service/{svc=0} svc && /9000/{bad=1} END{exit bad}' "$OUT" || fail "management port 9000 exposed by a Service"
pass "management port not in Service"

grep -q 'readOnlyRootFilesystem: true' "$OUT" || fail "read-only root filesystem missing"
grep -q 'runAsNonRoot: true' "$OUT" || fail "runAsNonRoot missing"
grep -q 'kind: PodDisruptionBudget' "$OUT" || fail "PDB missing"
grep -q 'kind: NetworkPolicy' "$OUT" || fail "NetworkPolicy missing"
grep -q 'podAntiAffinity' "$OUT" || fail "anti-affinity missing"
grep -q 'terminationGracePeriodSeconds: 60' "$OUT" || fail "grace period missing"
for ns in ingress-nginx traefik envoy-gateway-system; do
  grep -q "kubernetes.io/metadata.name: \"$ns\"" "$OUT" || fail "NetworkPolicy does not admit $ns"
done
pass "hardening, PDB, NetworkPolicy, spread, grace"

grep -q 'jgroups' "$OUT" && fail "no JGroups DNS option: the default jdbc-ping stack is used"
[ "$(grep -c '^kind: Service$' "$OUT")" -eq 1 ] || fail "only the HTTP Service is expected"
pass "clustering uses the default stack; one Service"

# Admin allowlist off by default: no admin Ingress.
[ "$(grep -c '^kind: Ingress$' "$OUT")" -eq 1 ] || fail "admin ingress rendered without CIDRs"
pass "no admin ingress without allowlist"

# Realm: placeholders only, no literal secret values.
grep -qF '${AUTH_PROXY_CLIENT_SECRET}' "$OUT" || fail "auth proxy client secret must be a placeholder"
grep -q 'https://app.example.com/oauth2/callback' "$OUT" || fail "auth proxy redirect URI wrong"
pass "realm import uses env placeholders"

# Admin allowlist on: admin Ingress limited to the CIDRs, for /admin and /realms/master.
ADM=$(mktemp)
helm template kc "$CHART" -f "$VALUES" --namespace kc --set 'ingress.adminAllowedCidrs={203.0.113.0/24}' > "$ADM"
grep -q 'whitelist-source-range: "203.0.113.0/24"' "$ADM" || fail "allowlist annotation missing"
grep -q 'path: /admin' "$ADM" || fail "admin path missing"
grep -q 'path: /realms/master' "$ADM" || fail "master realm path missing"
rm -f "$ADM"
pass "admin allowlist"

# Refusals: each must fail with a plain message.
expect_fail() {
  if helm template kc "$CHART" -f "$VALUES" "$@" >/dev/null 2>&1; then fail "expected refusal: $*"; fi
}
expect_fail --set database.caBundle=none
expect_fail --set database.sslMode=bogus
expect_fail --set hostname=http://plain.example.com
expect_fail --set replicas=0
expect_fail --set database.caBundle=custom
expect_fail --set 'ingress.adminAllowedCidrs={203.0.113.999}'
expect_fail --set 'ingress.adminAllowedCidrs={https://203.0.113.10}'
expect_fail --set 'ingress.adminAllowedCidrs={10.0.0.0/33}'
helm template kc "$CHART" -f "$VALUES" --set 'ingress.adminAllowedCidrs={203.0.113.10,10.0.0.0/8}' >/dev/null || fail "valid admin list refused"
pass "refuses insecure or broken settings and malformed admin lists"
# Downgrade guard: the known changeset list for the version is in the ConfigMap and the check uses it.
grep -q 'known-changesets.txt' "$OUT" || fail "known changeset list missing from ConfigMap"
grep -q 'a newer Keycloak' "$OUT" || fail "downgrade refusal message missing"
pass "downgrade guard present"
# Strategy: a fresh install (no live Deployment to compare with) uses RollingUpdate.
grep -q 'type: RollingUpdate' "$OUT" || fail "fresh install must use RollingUpdate"
pass "fresh install rolling"
# A keycloakVersion with no list is refused at render time, not silently unguarded.
if helm template kc "$CHART" -f "$VALUES" --set keycloakVersion=99.9.9 >/dev/null 2>&1; then fail "unknown keycloakVersion must be refused"; fi
pass "unknown keycloakVersion refused"
# AWS database: the cannot-reach message names the security group; other databases do not get the hint.
grep -q 'name: DB_HINT' "$OUT" || fail "AWS hint missing for caBundle aws"
pass "AWS cannot-reach hint present"
# Secrets Seagit does not store when empty must not be asked for: the pod would never start.
smtp() { helm template kc "$CHART" -f "$VALUES" --set realm.smtp.existingSecret=sec-x "$@" | grep -A6 'name: SMTP_PASSWORD' || true; }
[ -z "$(smtp --set realm.smtp.host=)" ] || fail "SMTP_PASSWORD asked for without an email server"
smtp --set realm.smtp.host=mail.example.com --set realm.smtp.user= | grep -q 'optional: true' || fail "an email server without a login needs no password"
if smtp --set realm.smtp.host=mail.example.com --set realm.smtp.user=u | grep -q optional; then fail "an email login needs its password"; fi
pass "SMTP password only when needed"
# DNS: external-dns publishes the per-cluster name only, on every Ingress.
LEAF="$(helm template kc "$CHART" -f "$VALUES" --set ingress.leafHost=kc-c1.example.com)"
[ "$(echo "$LEAF" | grep -c '^kind: Ingress')" = "$(echo "$LEAF" | grep -c 'ingress-hostname-source: annotation-only')" ] || fail "an Ingress lacks the external-dns marks"
echo "$LEAF" | grep -q 'external-dns.alpha.kubernetes.io/hostname: "kc-c1.example.com"' || fail "external-dns hostname"
pass "external-dns publishes the per-cluster name only"
# Groups: the Auth Proxy client gets a groups mapper (ID token, userinfo, access token), so the Auth Proxy's
# OIDC groups claim carries the Keycloak group names. Only the Auth Proxy client; none without it.
GRP="$(helm template kc "$CHART" -f "$VALUES" --set realm.authProxyClient.enabled=true)"
echo "$GRP" | grep -q '"protocolMapper": "oidc-group-membership-mapper"' || fail "no groups mapper on the Auth Proxy client"
echo "$GRP" | grep -q '"claim.name": "groups"' || fail "groups mapper claim is not groups"
echo "$GRP" | grep -q '"id.token.claim": "true"' || fail "groups mapper is not on the ID token"
echo "$GRP" | grep -q '"full.path": "true"' || fail "groups mapper must send full group paths (/sales/builders)"
NOGRP="$(helm template kc "$CHART" -f "$VALUES" --set realm.authProxyClient.enabled=false)"
echo "$NOGRP" | grep -q 'oidc-group-membership-mapper' && fail "groups mapper without an Auth Proxy client" || true
pass "groups mapper on the Auth Proxy client"
# Keycloak stores ${env.NAME} as plain text instead of the secret. Only ${NAME} is filled at import.
echo "$GRP" | grep -qF '"${AUTH_PROXY_CLIENT_SECRET}"' || fail "client secret is not a \${NAME} placeholder"
grep -vE '^ *(#|\{\{- /\*|Secrets are)' "$CHART/templates/configmap.yaml" | grep -qF '${env.' && fail "\${env.NAME} is never filled by Keycloak" || true
pass "realm secrets use placeholders Keycloak fills"

echo "ALL RENDER CHECKS PASSED"
