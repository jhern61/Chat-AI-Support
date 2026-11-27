{{- define "support-assistant.fullname" -}}
support-assistant
{{- end -}}

{{- define "support-assistant.labels" -}}
app.kubernetes.io/name: {{ include "support-assistant.fullname" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}
