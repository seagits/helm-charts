#!/usr/bin/env bash
# Every manifest must pass the API server's strict check. Seagit applies manifests strictly, so an
# unknown field that `helm install` only warns about stops the deploy there.
# Needs a cluster (kind is enough); nothing is created. Usage: strict_test.sh <kube-context> [chart dir]
set -euo pipefail
CTX="${1:?kube context}"
CHART="${2:-$(cd "$(dirname "$0")/.." && pwd)}"
VALUES="$CHART/tests/values-ci.yaml"
check() {
  local name="$1"; shift
  helm template strict "$CHART" -f "$VALUES" "$@" |
    kubectl --context "$CTX" create --dry-run=server --validate=strict -f - >/dev/null || { echo "FAIL: $name"; exit 1; }
  echo "ok: $name"
}
check "defaults"
check "one replica" --set replicas=1
check "three replicas" --set replicas=3
check "admin list" --set 'ingress.adminAllowedCidrs={203.0.113.10,10.0.0.0/8}'
check "node pool" --set nodeSelector.pool=builds --set 'tolerations[0].key=pool,tolerations[0].operator=Exists'
check "database without TLS, waiting" --set database.sslMode=disable --set database.caBundle=none --set database.waitSeconds=600
check "email server without login" --set realm.smtp.host=mail.example.com --set realm.smtp.user= --set realm.smtp.existingSecret=x
echo "ALL STRICT CHECKS PASSED"
