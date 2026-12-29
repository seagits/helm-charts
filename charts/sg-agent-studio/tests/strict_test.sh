#!/usr/bin/env bash
# Every manifest must pass the API server's strict check. Seagit applies manifests strictly, so an
# unknown field that `helm install` only warns about stops the deploy there. Covers every sign-in,
# table, tracing, publish-check, Step Functions and step option the platform can send.
# Needs a cluster (kind is enough); nothing is created. Usage: strict_test.sh <kube-context> [chart dir]
set -euo pipefail
CTX="${1:?kube context}"
CHART="${2:-$(cd "$(dirname "$0")/.." && pwd)}"
PW="--set auth.mode=password --set ingress.host=studio.example.com --set existingSecret=sec-studio"
PROXY="--set auth.mode=proxy --set ingress.host=studio.example.com --set existingSecret=sec-studio"
PROXY_URLS=(--set auth.checkUrl=http://auth.studio.svc.cluster.local:4180/oauth2/auth --set auth.signinUrl=https://studio.example.com/oauth2/start --set auth.signoutUrl=https://studio.example.com/oauth2/sign_out)
check() {
  local name="$1"; shift
  helm template strict "$CHART" "$@" |
    kubectl --context "$CTX" create --dry-run=server --validate=strict -f - >/dev/null || { echo "FAIL: $name"; exit 1; }
  echo "ok: $name"
}
check "password, defaults (gate off, no tracing)" $PW
check "password, table existing" $PW --set studio.tableMode=existing --set studio.table=seagit-agent-abc
check "password, MLflow tracing" $PW --set studio.mlflowTrackingUri=http://mlflow.ml.svc.cluster.local:5000
check "password, Evals gate warn" $PW --set studio.evalsUrl=http://evals.ev.svc.cluster.local:8080 --set studio.evalsGate=warn --set studio.evalsSuite=agent-gate
check "password, Evals gate block" $PW --set studio.evalsUrl=http://evals.ev.svc.cluster.local:8080 --set studio.evalsGate=block --set studio.evalsSuite=agent-gate
check "password, Step Functions on" $PW --set studio.stateMachineArn=arn:aws:states:us-east-1:123456789012:stateMachine:sgs-abc
check "password, steps allowed to the internet" $PW --set steps.allowInternet=true
check "password, node placement and IRSA role" $PW --set-json 'nodeSelector={"pool":"builds"}' --set-json 'tolerations=[{"key":"pool","operator":"Exists"}]' --set serviceAccount.roleArn=arn:aws:iam::123456789012:role/sgs-abc
check "proxy, Auth Proxy attach" $PROXY "${PROXY_URLS[@]}"
check "proxy, Auth Proxy with MLflow and Evals block" $PROXY "${PROXY_URLS[@]}" --set studio.mlflowTrackingUri=http://mlflow.ml.svc.cluster.local:5000 --set studio.evalsUrl=http://evals.ev.svc.cluster.local:8080 --set studio.evalsGate=block --set studio.evalsSuite=agent-gate
check "proxy, builder groups, leaf host and agent API Ingress" $PROXY "${PROXY_URLS[@]}" --set auth.builderGroups=studio-builders --set ingress.leafHost=studio-c1.example.com --set ingress.tlsSecret=tls-studio --set studio.publicUrl=https://studio.example.com
check "password, tools, retention and deploy path" $PW --set studio.toolHosts=api.example.com --set studio.chatRetentionDays=0 --set studio.modelsWithoutTools=nova-lite
check "proxy, publish check evals and deploy path" $PROXY "${PROXY_URLS[@]}" --set studio.publishCheck=evals --set studio.evalsUrl=http://evals.ev.svc.cluster.local:8080 --set studio.evalsGate=warn --set studio.evalsSuite=agent-gate
check "password, owner label and optional Secret" $PW --set seagit.deploymentId=dep123 --set existingSecret=sec-studio
echo "ALL STRICT CHECKS PASSED"
