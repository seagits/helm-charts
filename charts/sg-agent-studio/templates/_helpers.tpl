{{- define "sg-agent-studio.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 40 | trimSuffix "-" -}}
{{- end -}}

{{- define "sg-agent-studio.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 40 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name (include "sg-agent-studio.name" .) | trunc 40 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "sg-agent-studio.labels" -}}
app.kubernetes.io/name: {{ include "sg-agent-studio.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
{{- /* Owner label: destroy deletes every object carrying it (the platform's owner sweep). Set by the platform. */}}
{{- with .Values.seagit.deploymentId }}
seagit.io/deployment: {{ . | quote }}
{{- end }}
{{- end -}}

{{- define "sg-agent-studio.selector" -}}
app.kubernetes.io/name: {{ include "sg-agent-studio.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "sg-agent-studio.serviceAccountName" -}}
{{- default (include "sg-agent-studio.fullname" .) .Values.serviceAccount.name -}}
{{- end -}}

{{/* In-cluster base URL of the studio (the candidate URL Evals calls). Never reached through the Ingress. */}}
{{- define "sg-agent-studio.internalBaseUrl" -}}
{{- printf "http://%s.%s.svc.cluster.local" (include "sg-agent-studio.fullname" .) .Release.Namespace -}}
{{- end -}}

{{- define "sg-agent-studio.stepServiceAccountName" -}}
{{- /* One per studio: a shared name would go with the first studio deleted in the namespace. */}}
{{- default (printf "%s-step" (include "sg-agent-studio.fullname" .)) .Values.steps.serviceAccountName | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "sg-agent-studio.stepNamespace" -}}
{{- default .Release.Namespace (default .Values.steps.namespace .Values.studio.stepNamespace) -}}
{{- end -}}

{{/* Refuse to render a studio that is not behind sign-in. */}}
{{- define "sg-agent-studio.requireAuth" -}}
{{- if not (or (eq .Values.auth.mode "proxy") (eq .Values.auth.mode "password")) -}}
{{- fail "sg-agent-studio: auth.mode must be 'proxy' or 'password'. The studio is never published without sign-in." -}}
{{- end -}}
{{- if and (eq .Values.auth.mode "proxy") (or (not .Values.auth.authAnnotations) (not .Values.ingress.host) (not .Values.auth.trustedProxyCidrs)) -}}
{{- fail "sg-agent-studio: auth.mode proxy needs auth.authAnnotations (the Auth Proxy attach), auth.trustedProxyCidrs and ingress.host." -}}
{{- end -}}
{{- if and (ne .Values.studio.evalsGate "off") (or (not .Values.studio.evalsUrl) (not .Values.studio.evalsSuite)) -}}
{{- fail "sg-agent-studio: an Evals gate (warn or block) needs studio.evalsUrl and studio.evalsSuite." -}}
{{- end -}}
{{- if not (or (eq .Values.studio.evalsGate "off") (eq .Values.studio.evalsGate "warn") (eq .Values.studio.evalsGate "block")) -}}
{{- fail "sg-agent-studio: studio.evalsGate must be off, warn or block." -}}
{{- end -}}
{{- end -}}

{{- define "sg-agent-studio.nodePlacement" -}}
{{- with .Values.nodeSelector }}
nodeSelector: {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.tolerations }}
tolerations: {{- toYaml . | nindent 2 }}
{{- end }}
{{- end -}}
