#!/bin/sh
# Runs inside a pod. Prints one line per check: REACHED or BLOCKED (wget got an HTTP status line only if the TCP path worked).
reached() {
  out=$(wget -T 4 --no-check-certificate -S -O /dev/null "$1" 2>&1)
  if echo "$out" | grep -q "HTTP/"; then echo "REACHED $1"; else echo "BLOCKED $1"; fi
}
if nslookup kubernetes.default.svc.cluster.local >/dev/null 2>&1; then echo "DNS_OK"; else echo "DNS_BLOCKED"; fi
reached http://169.254.169.254/latest/meta-data/
reached https://kubernetes.default.svc/version
reached https://10.96.0.1:443/version
reached http://10.96.166.58/healthz
reached http://1.1.1.1/
reached https://example.com/
if [ -e /var/run/secrets/kubernetes.io/serviceaccount/token ]; then echo "TOKEN_PRESENT"; else echo "NO_TOKEN"; fi
