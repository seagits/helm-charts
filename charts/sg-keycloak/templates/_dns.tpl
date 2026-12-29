{{/*
external-dns publishes the per-cluster name only; Seagit points the app's name at it. Without these,
every external-dns in the cluster publishes the host itself, also in a parent zone.
*/}}
{{- define "sg-keycloak.dnsAnnotations" -}}
{{- with .Values.ingress.leafHost -}}
external-dns.alpha.kubernetes.io/hostname: {{ . | quote }}
external-dns.alpha.kubernetes.io/ingress-hostname-source: annotation-only
external-dns.alpha.kubernetes.io/ttl: "60"
{{- end }}
{{- end }}
