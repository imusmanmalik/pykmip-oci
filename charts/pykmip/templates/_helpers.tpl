{{- define "pykmip.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "pykmip.fullname" -}}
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

{{- define "pykmip.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "pykmip.selectorLabels" -}}
app.kubernetes.io/name: {{ include "pykmip.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "pykmip.labels" -}}
helm.sh/chart: {{ include "pykmip.chart" . }}
{{ include "pykmip.selectorLabels" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "pykmip.image" -}}
{{- if .Values.image.digest }}
{{- printf "%s@%s" .Values.image.repository .Values.image.digest }}
{{- else }}
{{- printf "%s:%s" .Values.image.repository (default .Chart.AppVersion .Values.image.tag) }}
{{- end }}
{{- end }}

{{- define "pykmip.tlsSecretName" -}}
{{- if and .Values.tls.certManager.enabled .Values.tls.existingSecret }}
{{- fail "set only one of tls.existingSecret and tls.certManager.enabled" }}
{{- else if .Values.tls.certManager.enabled }}
{{- printf "%s-tls" (include "pykmip.fullname" .) }}
{{- else }}
{{- required "set tls.existingSecret, or set tls.certManager.enabled to true" .Values.tls.existingSecret }}
{{- end }}
{{- end }}

{{- define "pykmip.listenProbe" -}}
exec:
  command:
    - /opt/pykmip/bin/python
    - -I
    - -c
    - |
      import sys
      for table in ("/proc/net/tcp", "/proc/net/tcp6"):
          for line in open(table):
              fields = line.split()
              if fields[1].endswith(":%04X" % 5696) and fields[3] == "0A":
                  sys.exit(0)
      sys.exit(1)
{{- end }}
