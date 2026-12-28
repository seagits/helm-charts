{{- define "sg-keycloak.name" -}}
{{- .Chart.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "sg-keycloak.labels" -}}
app.kubernetes.io/name: {{ include "sg-keycloak.name" . }}
app.kubernetes.io/instance: {{ .Release.Name | quote }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- if .Values.seagit.deploymentId }}
seagit.com/deployment: {{ .Values.seagit.deploymentId | quote }}
{{- end }}
{{- end -}}

{{- define "sg-keycloak.selector" -}}
app.kubernetes.io/name: {{ include "sg-keycloak.name" . }}
app.kubernetes.io/instance: {{ .Release.Name | quote }}
{{- end -}}

{{- define "sg-keycloak.sslmode" -}}
{{- $m := .Values.database.sslMode -}}
{{- if not (has $m (list "disable" "require" "verify-ca" "verify-full")) -}}
{{- fail (printf "database.sslMode must be disable, require, verify-ca or verify-full (got %q)" $m) -}}
{{- end -}}
{{- $m -}}
{{- end -}}

{{- /* Fail early, with a plain message, on values that would start a broken or insecure Keycloak. */ -}}
{{- define "sg-keycloak.validate" -}}
{{- if not .Values.hostname }}{{ fail "hostname is required (the public https URL, e.g. https://sso.acme.com)" }}{{ end -}}
{{- if not (hasPrefix "https://" .Values.hostname) }}{{ fail "hostname must start with https://" }}{{ end -}}
{{- if not .Values.database.host }}{{ fail "database.host is required" }}{{ end -}}
{{- if not (or .Values.database.existingSecret .Values.database.password) }}{{ fail "database.password (or database.existingSecret with key DB_PASSWORD) is required" }}{{ end -}}
{{- if not (or .Values.bootstrapAdmin.existingSecret .Values.bootstrapAdmin.password) }}{{ fail "bootstrapAdmin.password (or existingSecret with key KC_BOOTSTRAP_ADMIN_PASSWORD) is required" }}{{ end -}}
{{- if and .Values.realm.smtp.host (not (or .Values.realm.smtp.existingSecret .Values.realm.smtp.password)) }}{{ fail "realm.smtp.password is required when smtp.host is set" }}{{ end -}}
{{- if and .Values.realm.identityProviders.google.enabled (not (or .Values.realm.identityProviders.google.existingSecret .Values.realm.identityProviders.google.clientSecret)) }}{{ fail "Google login needs a client secret" }}{{ end -}}
{{- if and .Values.realm.identityProviders.github.enabled (not (or .Values.realm.identityProviders.github.existingSecret .Values.realm.identityProviders.github.clientSecret)) }}{{ fail "GitHub login needs a client secret" }}{{ end -}}
{{- if and .Values.realm.authProxyClient.enabled (not (or .Values.realm.authProxyClient.existingSecret .Values.realm.authProxyClient.secret)) }}{{ fail "the Auth Proxy client needs a secret" }}{{ end -}}
{{- if not .Values.realm.name }}{{ fail "realm.name is required" }}{{ end -}}
{{- $mode := include "sg-keycloak.sslmode" . -}}
{{- if and (has $mode (list "verify-ca" "verify-full")) (eq .Values.database.caBundle "none") }}{{ fail "database.sslMode verify-ca/verify-full needs a CA: set caBundle to aws or custom" }}{{ end -}}
{{- if and (eq .Values.database.caBundle "custom") (not (or .Values.database.customCaBase64 .Values.database.customCaPem)) }}{{ fail "database.caBundle is custom but no CA is given (customCaBase64)" }}{{ end -}}
{{- if lt (int .Values.replicas) 1 }}{{ fail "replicas must be 1 or more" }}{{ end -}}
{{- range .Values.ingress.adminAllowedCidrs }}{{- if not (regexMatch "^((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\\.){3}(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])(/(3[0-2]|[12]?[0-9]))?$" .) }}{{ fail (printf "ingress.adminAllowedCidrs: %q is not an IPv4 address or CIDR range" .) }}{{ end }}{{- end -}}
{{- if and .Values.realm.authProxyClient.enabled (not .Values.realm.authProxyClient.authProxyHost) }}{{ fail "realm.authProxyClient.authProxyHost is required when the Auth Proxy client is enabled" }}{{ end -}}
{{- end -}}

{{- /* A Secret key: the named existing Secret when given, else the Secret this chart creates. */ -}}
{{- define "sg-keycloak.secretName" -}}
{{- .existing | default (printf "%s-secrets" .root.Release.Name) -}}
{{- end -}}

{{- /*
Deployment strategy. Keycloak supports rolling updates only inside one major.minor line (patch releases).
A different line (for example 26.7 -> 26.8) stops the old pods first: Recreate, which means a short outage.
The live Deployment is read with lookup; an unreadable live version is treated as a change (safe side).
*/ -}}
{{- define "sg-keycloak.strategy" -}}
{{- $live := lookup "apps/v1" "Deployment" .Release.Namespace .Release.Name -}}
{{- $type := "RollingUpdate" -}}
{{- if $live -}}
{{- $liveImg := (index $live.spec.template.spec.containers 0).image -}}
{{- $target := printf "%s:%s" .Values.image.repository .Values.image.tag -}}
{{- if ne $liveImg $target -}}
{{- $liveLine := regexFind "[0-9]+\\.[0-9]+" (regexFind "[0-9]+\\.[0-9]+(\\.[0-9]+)?$" $liveImg | default "") -}}
{{- $wantLine := regexFind "[0-9]+\\.[0-9]+" (.Values.keycloakVersion | default "") -}}
{{- if or (not $liveLine) (ne $liveLine $wantLine) -}}
{{- $type = "Recreate" -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $type -}}
{{- end -}}
