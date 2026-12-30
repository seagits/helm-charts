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

{{/* The public address of the agent API (the SDK base_url is this + /v1/agents/{id}). Defaults to the studio host. */}}
{{- define "sg-agent-studio.publicUrl" -}}
{{- if .Values.studio.publicUrl -}}
{{- .Values.studio.publicUrl -}}
{{- else if .Values.ingress.host -}}
{{- printf "https://%s" .Values.ingress.host -}}
{{- end -}}
{{- end -}}

{{/* external-dns marks for every Ingress of the studio (YAML map text, "{}" when there is no leaf host).
     external-dns publishes the per-cluster name only; Seagit points the app's name at it. */}}
{{- define "sg-agent-studio.externalDnsAnnotations" -}}
{{- $ann := dict -}}
{{- with .Values.ingress.leafHost -}}
{{- $_ := set $ann "external-dns.alpha.kubernetes.io/hostname" . -}}
{{- $_ := set $ann "external-dns.alpha.kubernetes.io/ingress-hostname-source" "annotation-only" -}}
{{- $_ := set $ann "external-dns.alpha.kubernetes.io/ttl" "60" -}}
{{- end -}}
{{- toYaml $ann -}}
{{- end -}}

{{/* Refuse to render a studio that is not behind sign-in. */}}
{{- define "sg-agent-studio.requireAuth" -}}
{{- if not (or (eq .Values.auth.mode "proxy") (eq .Values.auth.mode "password")) -}}
{{- fail "sg-agent-studio: auth.mode must be 'proxy' or 'password'. The studio is never published without sign-in." -}}
{{- end -}}
{{- if and (eq .Values.auth.mode "proxy") (or (not .Values.auth.checkUrl) (not .Values.auth.signinUrl) (not .Values.auth.signoutUrl) (not .Values.ingress.host)) -}}
{{- fail "sg-agent-studio: auth.mode proxy needs auth.checkUrl, auth.signinUrl, auth.signoutUrl and ingress.host." -}}
{{- end -}}
{{- if and (ne .Values.auth.mode "proxy") .Values.auth.builderGroups -}}
{{- fail "sg-agent-studio: auth.builderGroups needs auth.mode proxy (the password sign-in has one admin)." -}}
{{- end -}}
{{- if and (ne .Values.studio.evalsGate "off") (or (not .Values.studio.evalsUrl) (not .Values.studio.evalsSuite)) -}}
{{- fail "sg-agent-studio: an Evals gate (warn or block) needs studio.evalsUrl and studio.evalsSuite." -}}
{{- end -}}
{{- if not (or (eq .Values.studio.evalsGate "off") (eq .Values.studio.evalsGate "warn") (eq .Values.studio.evalsGate "block")) -}}
{{- fail "sg-agent-studio: studio.evalsGate must be off, warn or block." -}}
{{- end -}}
{{- if and .Values.platform.portalUrl (not (hasPrefix "https://" .Values.platform.portalUrl)) -}}
{{- fail "sg-agent-studio: platform.portalUrl must be an https address (or empty: skill repositories off)." -}}
{{- end -}}
{{- if and .Values.platform.portalUrl (not .Values.platform.stackId) -}}
{{- fail "sg-agent-studio: platform.portalUrl needs platform.stackId (the studio asks for its repositories with it)." -}}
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
