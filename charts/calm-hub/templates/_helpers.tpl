{{/*
Chart name and fully qualified app name.
*/}}
{{- define "calm-hub.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "calm-hub.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{- define "calm-hub.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "calm-hub.labels" -}}
helm.sh/chart: {{ include "calm-hub.chart" . }}
{{ include "calm-hub.selectorLabels" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "calm-hub.selectorLabels" -}}
app.kubernetes.io/name: {{ include "calm-hub.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "calm-hub.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "calm-hub.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/*
Image reference: repository:tag, plus @digest when set.
*/}}
{{- define "calm-hub.image" -}}
{{- $tag := default .Chart.AppVersion .Values.image.tag -}}
{{- if .Values.image.digest -}}
{{- printf "%s:%s@%s" .Values.image.repository $tag .Values.image.digest -}}
{{- else -}}
{{- printf "%s:%s" .Values.image.repository $tag -}}
{{- end -}}
{{- end }}

{{/*
True when Hub terminates TLS itself (secure profile).
*/}}
{{- define "calm-hub.hubTls" -}}
{{- if eq .Values.auth.profile "secure" }}true{{ end -}}
{{- end }}

{{- define "calm-hub.containerPort" -}}
{{- if eq .Values.auth.profile "secure" }}8443{{ else }}8080{{ end -}}
{{- end }}

{{- define "calm-hub.probeScheme" -}}
{{- if eq .Values.auth.profile "secure" }}HTTPS{{ else }}HTTP{{ end -}}
{{- end }}

{{/*
Validate required values and consistency. Fails the render with a clear message.
*/}}
{{- define "calm-hub.validate" -}}
{{- if not .Values.baseUrl }}
{{- fail "baseUrl is required: set it to the public URL of Hub, for example https://calm-hub.example.com" }}
{{- end }}
{{- if hasSuffix "/" .Values.baseUrl }}
{{- fail "baseUrl must not end with a slash" }}
{{- end }}
{{- if not .Values.mongodb.existingSecret }}
{{- fail "mongodb.existingSecret is required: name of a Secret holding the MongoDB connection string" }}
{{- end }}
{{- if not (has .Values.auth.profile (list "secure" "proxy-auth" "no-auth")) }}
{{- fail "auth.profile must be one of: secure, proxy-auth, no-auth" }}
{{- end }}
{{- if and (eq .Values.auth.profile "no-auth") (not .Values.auth.allowNoAuth) }}
{{- fail "auth.profile=no-auth gives open access. Set auth.allowNoAuth=true to confirm this is a throwaway install." }}
{{- end }}
{{- if eq .Values.auth.profile "secure" }}
{{- if not .Values.auth.oidc.authServerUrl }}
{{- fail "auth.oidc.authServerUrl is required for the secure profile" }}
{{- end }}
{{- if not .Values.tls.secretName }}
{{- fail "tls.secretName is required for the secure profile (Hub terminates TLS itself)" }}
{{- end }}
{{- if eq .Values.auth.oidc.tlsVerification "none" }}
{{- fail "auth.oidc.tlsVerification=none disables IdP certificate checks. Use required, or certificate-validation." }}
{{- end }}
{{- end }}
{{- end }}
