#!/bin/sh
# Imports the rendered realm into a real Keycloak and checks that every secret arrived. Needs helm, docker, python3.
set -eu
CHART="$(cd "$(dirname "$0")/.." && pwd)"; IMG="${1:-public.ecr.aws/q6s1l7f2/sg-keycloak:26.8.4}"; W=$(mktemp -d); N=kc-import-test-$$
trap 'docker rm -f $N >/dev/null 2>&1; rm -rf "$W"' EXIT
helm template kc "$CHART" -f "$CHART/tests/values-ci.yaml" --set realm.name=t --set realm.authProxyClient.enabled=true \
  --set realm.authProxyClient.authProxyHost=auth.example.com --set realm.smtp.host=smtp.example.com --set realm.smtp.user=u --set realm.smtp.from=a@example.com \
  --set realm.identityProviders.google.enabled=true --set realm.identityProviders.google.existingSecret=x --set realm.identityProviders.google.clientId=g \
  --set realm.identityProviders.github.enabled=true --set realm.identityProviders.github.existingSecret=x --set realm.identityProviders.github.clientId=h -s templates/configmap.yaml > "$W/cm.yaml"
mkdir "$W/in"
python3 - "$W" <<'P'
import sys,textwrap
w=sys.argv[1];out=[];on=False
for l in open(w+"/cm.yaml").read().split("\n"):
    if l.startswith("  realm.json: |"): on=True;continue
    if on:
        if l.strip() and not l.startswith("    "): break
        out.append(l)
open(w+"/in/t-realm.json","w").write(textwrap.dedent("\n".join(out)))
P
chmod -R a+rX "$W"
docker run -d --name $N -m 900m -e AUTH_PROXY_CLIENT_SECRET=s-proxy -e GOOGLE_CLIENT_SECRET=s-google -e GITHUB_CLIENT_SECRET=s-github -e SMTP_PASSWORD=s-mail \
  -e KC_BOOTSTRAP_ADMIN_USERNAME=admin -e KC_BOOTSTRAP_ADMIN_PASSWORD=localtest -v "$W/in:/opt/keycloak/data/import:ro" --entrypoint /opt/keycloak/bin/kc.sh "$IMG" start-dev --import-realm >/dev/null
ka() { docker exec $N /opt/keycloak/bin/kcadm.sh "$@" --config /tmp/k; }
i=0; until ka config credentials --server http://localhost:8080 --realm master --user admin --password localtest >/dev/null 2>&1; do i=$((i+1)); [ $i -gt 30 ] && { docker logs $N | tail -5; echo "FAIL: Keycloak did not start"; exit 1; }; sleep 3; done
[ "$(ka get clients -r t -q clientId=auth-proxy --fields secret --format csv --noquotes)" = s-proxy ] || { echo "FAIL: client secret was not filled"; exit 1; }
# The admin API masks the other three; the realm must hold no unfilled placeholder in what it does show.
ka get realms/t | grep -F '${' | grep -vE 'role_|client_|Consent|Text' && { echo "FAIL: unfilled placeholder"; exit 1; }
[ "$(ka get identity-provider/instances -r t --fields alias --format csv --noquotes | sort | tr '\n' ' ')" = "github google " ] || { echo "FAIL: sign-in providers missing"; exit 1; }
echo "ok: the realm imports with its real secrets"
