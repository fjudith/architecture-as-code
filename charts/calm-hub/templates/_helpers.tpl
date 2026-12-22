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

{{/*
True when Hub verifies the DocumentDB gateway against a CA from a Secret.
*/}}
{{- define "calm-hub.documentdb.ca" -}}
{{- if and (ne .Values.mongodb.mode "external") (eq .Values.mongodb.documentdb.tls.mode "ca") }}true{{ end -}}
{{- end }}

{{/*
Extension sidecars. Both are rendered from one template, so each is a dict with the values block, the
extension id and the environment variable that names its export folder.
*/}}
{{- define "calm-hub.extensions.hubUrl" -}}
{{- if .Values.extensions.hubUrl -}}
{{- .Values.extensions.hubUrl -}}
{{- else if eq .Values.auth.profile "secure" -}}
{{- .Values.baseUrl -}}
{{- else -}}
http://127.0.0.1:8080
{{- end -}}
{{- end }}

{{- define "calm-hub.extensions.sidecar" -}}
{{- $root := .root -}}
{{- $e := .ext -}}
- name: {{ .id }}
  image: {{ include "calm-hub.extensions.image" $e.image | quote }}
  imagePullPolicy: {{ $e.image.pullPolicy }}
  # Native sidecar: starts before Hub, keeps running with the pod.
  restartPolicy: Always
  securityContext:
    {{- toYaml $root.Values.securityContext | nindent 4 }}
  env:
    # Loopback only. Hub calls the sidecar on 127.0.0.1, so no other pod can reach it.
    - name: HOST
      value: "127.0.0.1"
    - name: PORT
      value: {{ $e.port | quote }}
    - name: CALM_HUB_URL
      value: {{ include "calm-hub.extensions.hubUrl" $root | quote }}
    # The calm.hub.base-url of Hub, which Hub signs as the issuer.
    - name: CALM_HUB_ISSUER
      value: {{ $root.Values.baseUrl | quote }}
    - name: {{ .exportVar }}
      value: /extensions
    {{- with $e.extraEnv }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
  # kubelet probes reach the pod IP, not loopback, so the probe runs inside the container.
  startupProbe:
    exec:
      command:
        - node
        - -e
        - "fetch('http://127.0.0.1:' + process.env.PORT + '/healthz').then((r) => process.exit(r.ok ? 0 : 1), () => process.exit(1))"
    periodSeconds: 2
    timeoutSeconds: 3
    failureThreshold: 30
  resources:
    {{- toYaml $e.resources | nindent 4 }}
  volumeMounts:
    - name: extensions
      mountPath: /extensions
    - name: tmp
      mountPath: /tmp
{{- end }}

{{- define "calm-hub.extensions.image" -}}
{{- if .digest -}}
{{- printf "%s:%s@%s" .repository .tag .digest -}}
{{- else -}}
{{- printf "%s:%s" .repository .tag -}}
{{- end -}}
{{- end }}

{{- define "calm-hub.containerPort" -}}
{{- if eq .Values.auth.profile "secure" }}8443{{ else }}8080{{ end -}}
{{- end }}

{{- define "calm-hub.probeScheme" -}}
{{- if eq .Values.auth.profile "secure" }}HTTPS{{ else }}HTTP{{ end -}}
{{- end }}

{{/*
DocumentDB names and endpoints.
*/}}
{{- define "calm-hub.documentdb.operatorName" -}}
{{- default (printf "%s-db" (include "calm-hub.fullname" .)) .Values.mongodb.documentdb.operator.name -}}
{{- end }}

{{- define "calm-hub.documentdb.standaloneName" -}}
{{- printf "%s-documentdb" (include "calm-hub.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end }}

{{- define "calm-hub.documentdb.host" -}}
{{- if .Values.mongodb.documentdb.host -}}
{{- .Values.mongodb.documentdb.host -}}
{{- else if eq .Values.mongodb.mode "documentdb-operator" -}}
{{- printf "documentdb-service-%s.%s.svc" (include "calm-hub.documentdb.operatorName" .) .Release.Namespace -}}
{{- else -}}
{{- printf "%s.%s.svc" (include "calm-hub.documentdb.standaloneName" .) .Release.Namespace -}}
{{- end -}}
{{- end }}

{{/*
Connection string for DocumentDB. $(DOCDB_USERNAME) and $(DOCDB_PASSWORD) are expanded by Kubernetes
from earlier env entries of the same container.
*/}}
{{- define "calm-hub.documentdb.connectionString" -}}
{{- $d := .Values.mongodb.documentdb -}}
{{- $q := list "directConnection=true" "tls=true" -}}
{{- if eq .Values.mongodb.mode "documentdb-operator" -}}
{{- $q = concat $q (list "authMechanism=SCRAM-SHA-256" "replicaSet=rs0") -}}
{{- end -}}
{{- if eq $d.tls.mode "insecure" -}}
{{- $q = append $q "tlsAllowInvalidCertificates=true" -}}
{{- end -}}
{{- printf "mongodb://$(DOCDB_USERNAME):$(DOCDB_PASSWORD)@%s:%d/?%s" (include "calm-hub.documentdb.host" .) (int $d.port) (join "&" $q) -}}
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
{{- if not (has .Values.mongodb.mode (list "external" "documentdb-standalone" "documentdb-operator")) }}
{{- fail "mongodb.mode must be one of: external, documentdb-standalone, documentdb-operator" }}
{{- end }}
{{- if eq .Values.mongodb.mode "external" }}
{{- if not .Values.mongodb.external.existingSecret }}
{{- fail "mongodb.external.existingSecret is required: name of a Secret holding the MongoDB connection string" }}
{{- end }}
{{- else }}
{{- $d := .Values.mongodb.documentdb }}
{{- if not $d.credentialsSecret }}
{{- fail "mongodb.documentdb.credentialsSecret is required: an existing Secret with the keys username and password" }}
{{- end }}
{{- if not (has $d.tls.mode (list "insecure" "ca")) }}
{{- fail "mongodb.documentdb.tls.mode must be insecure or ca" }}
{{- end }}
{{- if eq $d.tls.mode "insecure" }}
{{- if not $d.tls.allowInsecure }}
{{- fail "mongodb.documentdb.tls.mode=insecure skips gateway certificate checks. Set mongodb.documentdb.tls.allowInsecure=true to confirm, or use tls.mode=ca with a CA Secret." }}
{{- end }}
{{- else }}
{{- if eq .Values.mongodb.mode "documentdb-standalone" }}
{{- fail "mongodb.documentdb.tls.mode=ca is not available in documentdb-standalone mode: the image generates its own certificate" }}
{{- end }}
{{- if not $d.tls.caSecret }}
{{- fail "mongodb.documentdb.tls.caSecret is required when tls.mode=ca (Secret with key ca.crt)" }}
{{- end }}
{{- end }}
{{- if eq .Values.mongodb.mode "documentdb-operator" }}
{{- $n := int $d.operator.instancesPerNode }}
{{- if or (lt $n 1) (gt $n 3) }}
{{- fail "mongodb.documentdb.operator.instancesPerNode must be between 1 and 3" }}
{{- end }}
{{- if gt (len (include "calm-hub.documentdb.operatorName" .)) 44 }}
{{- fail "mongodb.documentdb.operator.name must be 44 characters or fewer, otherwise the operator shortens the Service name" }}
{{- end }}
{{- end }}
{{- end }}
{{- if .Values.extensions.enabled }}
{{- if not .Values.extensions.identity.existingSecret }}
{{- fail "extensions.identity.existingSecret is required when extensions.enabled=true: a Secret with the EC key pair Hub signs identity assertions with (see values.yaml)" }}
{{- end }}
{{- if not (or .Values.extensions.c4.enabled .Values.extensions.eaLayers.enabled) }}
{{- fail "extensions.enabled=true needs at least one of extensions.c4.enabled, extensions.eaLayers.enabled" }}
{{- end }}
{{- if semverCompare "<1.29.0-0" .Capabilities.KubeVersion.Version }}
{{- fail (printf "extensions run as native sidecars, which need Kubernetes 1.29 or later (found %s)" .Capabilities.KubeVersion.Version) }}
{{- end }}
{{- end }}
{{- if and .Values.gateway.enabled (not .Values.gateway.parentRefs) }}
{{- fail "gateway.parentRefs is required when gateway.enabled=true" }}
{{- end }}
{{- if and .Values.gateway.enabled (include "calm-hub.hubTls" .) (not .Values.gateway.backendTLS.enabled) (not .Values.gateway.backendTLS.managedExternally) }}
{{- fail "Hub serves HTTPS only under the secure profile. Enable gateway.backendTLS (BackendTLSPolicy), set gateway.backendTLS.managedExternally=true, or use auth.profile=proxy-auth." }}
{{- end }}
{{- if and .Values.gateway.enabled .Values.gateway.backendTLS.enabled (not .Values.gateway.backendTLS.hostname) }}
{{- fail "gateway.backendTLS.hostname is required when gateway.backendTLS.enabled=true" }}
{{- end }}
{{- if and .Values.gateway.enabled .Values.gateway.backendTLS.enabled (not .Values.gateway.backendTLS.caCertificateRefs) (not .Values.gateway.backendTLS.wellKnownCACertificates) }}
{{- fail "gateway.backendTLS needs caCertificateRefs or wellKnownCACertificates" }}
{{- end }}
{{- if and .Values.gateway.enabled (not .Values.gateway.hostnames) (not .Values.ingress.host) }}
{{- fail "gateway.hostnames or ingress.host is required when gateway.enabled=true" }}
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
