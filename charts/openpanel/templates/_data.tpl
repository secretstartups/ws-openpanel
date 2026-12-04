{{/*
Data of the release ConfigMap and Secret, shared with the hook copies the
migrations Job reads in hook mode (migrations/hook-resources.yaml).
*/}}
{{- define "openpanel.configData" -}}
NODE_ENV: production
SELF_HOSTED: {{ .Values.config.selfHosted | quote }}
LOG_LEVEL: {{ .Values.config.logLevel | quote }}
ALLOW_REGISTRATION: {{ .Values.config.allowRegistration | quote }}
ALLOW_INVITATION: {{ .Values.config.allowInvitation | quote }}
BATCH_SIZE: {{ .Values.config.batchSize | quote }}
BATCH_INTERVAL: {{ .Values.config.batchIntervalMs | quote }}
DASHBOARD_URL: {{ required "config.dashboardUrl is required" .Values.config.dashboardUrl | quote }}
API_URL: {{ required "config.apiUrl is required" .Values.config.apiUrl | quote }}
API_URL_SSR: {{ include "openpanel.apiUrlSsr" . | quote }}
{{- if .Values.config.googleRedirectUri }}
GOOGLE_REDIRECT_URI: {{ .Values.config.googleRedirectUri | quote }}
{{- end }}
KAFKA_BROKERS: {{ include "openpanel.kafkaBrokers" . | quote }}
KAFKA_EVENTS_TOPIC_PARTITIONS: {{ .Values.config.kafkaEventsTopicPartitions | quote }}
{{- if .Values.externalKafka.ssl }}
KAFKA_SSL: "true"
{{- if .Values.externalKafka.sslCaPath }}
KAFKA_SSL_CA_PATH: {{ .Values.externalKafka.sslCaPath | quote }}
{{- end }}
{{- end }}
{{- if .Values.externalKafka.sasl.enabled }}
KAFKA_SASL_USERNAME: {{ .Values.externalKafka.sasl.username | quote }}
KAFKA_SASL_MECHANISM: {{ .Values.externalKafka.sasl.mechanism | quote }}
{{- end }}
DISABLE_PING: {{ .Values.config.disablePing | quote }}
DISABLE_FAVICON_FETCH: {{ .Values.config.disableFaviconFetch | quote }}
# The migrations Job owns schema migrations (see templates/migrations/job.yaml);
# a replica must never also race to apply them on boot.
AUTOMATIC_MIGRATIONS: "false"
{{- end -}}

{{- define "openpanel.secretData" -}}
COOKIE_SECRET: {{ required "secrets.cookieSecret is required (openssl rand -base64 32)" .Values.secrets.cookieSecret | quote }}
AUTH_SECRET: {{ .Values.secrets.authSecret | quote }}
ENCRYPTION_KEY: {{ .Values.secrets.encryptionKey | quote }}
ADMIN_USERNAME: {{ .Values.secrets.adminUsername | quote }}
ADMIN_PASSWORD: {{ .Values.secrets.adminPassword | quote }}
EMAIL_SENDER: {{ .Values.secrets.emailSender | quote }}
RESEND_API_KEY: {{ .Values.secrets.resendApiKey | quote }}
GOOGLE_CLIENT_ID: {{ .Values.secrets.googleClientId | quote }}
GOOGLE_CLIENT_SECRET: {{ .Values.secrets.googleClientSecret | quote }}
GITHUB_CLIENT_ID: {{ .Values.secrets.githubClientId | quote }}
GITHUB_CLIENT_SECRET: {{ .Values.secrets.githubClientSecret | quote }}
OPENAI_API_KEY: {{ .Values.secrets.openaiApiKey | quote }}
ANTHROPIC_API_KEY: {{ .Values.secrets.anthropicApiKey | quote }}
{{- /*
Datastore passwords only land here when there is nowhere else for them to
come from: a bundled subchart generates its own Secret, and an
external*.existingSecret is used as-is. See openpanel.*PasswordRef in
_helpers.tpl, which these three keys must stay in sync with.
*/}}
{{- if and (not .Values.postgresql.enabled) (not .Values.externalPostgresql.existingSecret) }}
POSTGRES_PASSWORD: {{ required "externalPostgresql.password is required when postgresql.enabled is false and externalPostgresql.existingSecret is unset" .Values.externalPostgresql.password | quote }}
{{- end }}
{{- if and (not .Values.redis.enabled) (not .Values.externalRedis.existingSecret) .Values.externalRedis.password }}
REDIS_PASSWORD: {{ .Values.externalRedis.password | quote }}
{{- end }}
{{- if and (not .Values.clickhouse.enabled) (not .Values.externalClickhouse.existingSecret) }}
CLICKHOUSE_PASSWORD: {{ .Values.externalClickhouse.password | quote }}
{{- end }}
{{- if and .Values.externalKafka.sasl.enabled (not .Values.externalKafka.sasl.existingSecret) }}
KAFKA_SASL_PASSWORD: {{ required "externalKafka.sasl.password is required when externalKafka.sasl.enabled is true and no existingSecret is set" .Values.externalKafka.sasl.password | quote }}
{{- end }}
{{- end -}}
