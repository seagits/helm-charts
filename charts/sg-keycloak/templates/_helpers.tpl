{{- define "sg-keycloak.name" -}}
{{- .Chart.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "sg-keycloak.labels" -}}
app.kubernetes.io/name: {{ include "sg-keycloak.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- if .Values.seagit.deploymentId }}
seagit.com/deployment: {{ .Values.seagit.deploymentId | quote }}
{{- end }}
{{- end -}}

{{- define "sg-keycloak.selector" -}}
app.kubernetes.io/name: {{ include "sg-keycloak.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "sg-keycloak.headless" -}}
{{- printf "%s-discovery" .Release.Name -}}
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
{{- if not .Values.database.existingSecret }}{{ fail "database.existingSecret is required (key DB_PASSWORD)" }}{{ end -}}
{{- if not .Values.bootstrapAdmin.existingSecret }}{{ fail "bootstrapAdmin.existingSecret is required (key KC_BOOTSTRAP_ADMIN_PASSWORD)" }}{{ end -}}
{{- if not .Values.realm.name }}{{ fail "realm.name is required" }}{{ end -}}
{{- $mode := include "sg-keycloak.sslmode" . -}}
{{- if and (has $mode (list "verify-ca" "verify-full")) (eq .Values.database.caBundle "none") }}{{ fail "database.sslMode verify-ca/verify-full needs a CA: set caBundle to aws or custom" }}{{ end -}}
{{- if and (eq .Values.database.caBundle "custom") (not .Values.database.customCaPem) }}{{ fail "database.caBundle is custom but customCaPem is empty" }}{{ end -}}
{{- if lt (int .Values.replicas) 1 }}{{ fail "replicas must be 1 or more" }}{{ end -}}
{{- if and .Values.realm.authProxyClient.enabled (not .Values.realm.authProxyClient.authProxyHost) }}{{ fail "realm.authProxyClient.authProxyHost is required when the Auth Proxy client is enabled" }}{{ end -}}
{{- end -}}
