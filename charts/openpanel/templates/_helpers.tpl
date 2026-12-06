{{/*
Chart name, truncated and DNS-1123 safe.
*/}}
{{- define "openpanel.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Fully qualified app name: <release>-<chart> unless the release name already
contains the chart name, or fullnameOverride is set.
*/}}
{{- define "openpanel.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "openpanel.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Standard labels, applied to every resource's .metadata.labels.
*/}}
{{- define "openpanel.labels" -}}
helm.sh/chart: {{ include "openpanel.chart" . }}
{{ include "openpanel.selectorLabels" . }}
app.kubernetes.io/version: {{ .Values.image.tag | default .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: openpanel
{{- with .Values.commonLabels }}
{{ toYaml . }}
{{- end }}
{{- end -}}

{{/*
Selector labels, stable across upgrades — never include version/chart here.
Usage: include "openpanel.selectorLabels" (dict "context" . "component" "api")
*/}}
{{- define "openpanel.selectorLabels" -}}
app.kubernetes.io/name: {{ include "openpanel.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "openpanel.componentLabels" -}}
{{ include "openpanel.labels" .context }}
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{- define "openpanel.componentSelectorLabels" -}}
{{ include "openpanel.selectorLabels" .context }}
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{/*
Worker pools (docs/OPS_DEPLOY_MIGRATION.md's production topology: a dedicated
`events` pool alongside the general one) render as one Deployment each, so
each pool needs its own selector on top of the shared "component: worker"
label the NetworkPolicy and any `kubectl get -l component=worker` use.
Usage: include "openpanel.workerSelectorLabels" (dict "context" . "pool" $poolName)
*/}}
{{- define "openpanel.workerLabels" -}}
{{ include "openpanel.componentLabels" (dict "context" .context "component" "worker") }}
app.kubernetes.io/worker-pool: {{ .pool }}
{{- end -}}

{{- define "openpanel.workerSelectorLabels" -}}
{{ include "openpanel.componentSelectorLabels" (dict "context" .context "component" "worker") }}
app.kubernetes.io/worker-pool: {{ .pool }}
{{- end -}}

{{/*
Defaults for a worker pool's fields, deep-merged under whatever a user's
pool entry actually sets (see worker/deployment.yaml, hpa.yaml, pdb.yaml:
`merge $pool (include "openpanel.workerPoolDefaults" $ | fromYaml)`). Without
this, adding a pool with only `enabledQueues` set — the whole point of
worker.pools.events in values.yaml's commented example — would nil-pointer on
every field `worker.pools.default` happens to have populated but the new
entry doesn't; Helm never merges a map VALUE across sibling keys on its own.
*/}}
{{- define "openpanel.workerPoolDefaults" -}}
enabledQueues: ""
replicas: 2
port: 3000
resources:
  requests:
    cpu: 500m
    memory: 1Gi
  limits:
    cpu: "2"
    memory: 4Gi
autoscaling:
  enabled: false
  minReplicas: 2
  maxReplicas: 8
  targetCPUUtilizationPercentage: 70
  targetMemoryUtilizationPercentage: ""
podDisruptionBudget:
  enabled: true
  minAvailable: 1
terminationGracePeriodSeconds: 60
topologySpreadConstraints:
  enabled: false
  maxSkew: 1
  topologyKey: kubernetes.io/hostname
nodeSelector: {}
tolerations: []
affinity: {}
podAnnotations: {}
extraEnv: []
{{- end -}}

{{/*
The app ServiceAccount is "<fullname>-app", never the bare fullname: the
redpanda subchart names its own ServiceAccount after the release, and
fullname is the release name whenever that contains "openpanel".
*/}}
{{- define "openpanel.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (printf "%s-app" (include "openpanel.fullname" .) | trunc 63 | trimSuffix "-") .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/*
Image references. apps/api/Dockerfile and apps/start/Dockerfile each publish
one image; `tag` defaults to .Chart.AppVersion (never "latest").
*/}}
{{- define "openpanel.apiImage" -}}
{{- $tag := .Values.image.tag | default .Chart.AppVersion -}}
{{- printf "%s:%s" .Values.image.apiRepository $tag -}}
{{- end -}}

{{- define "openpanel.dashboardImage" -}}
{{- $tag := .Values.image.tag | default .Chart.AppVersion -}}
{{- printf "%s:%s" .Values.image.dashboardRepository $tag -}}
{{- end -}}

{{- define "openpanel.imagePullSecrets" -}}
{{- if .Values.image.pullSecrets }}
imagePullSecrets:
{{- range .Values.image.pullSecrets }}
{{- if kindIs "map" . }}
  - name: {{ required "image.pullSecrets entries need a name" .name }}
{{- else }}
  - name: {{ . }}
{{- end }}
{{- end }}
{{- end -}}
{{- end -}}

{{/*
Secret name: user-supplied existingSecret, or the one this chart renders.
*/}}
{{- define "openpanel.secretName" -}}
{{- default (printf "%s-secrets" (include "openpanel.fullname" .)) .Values.secrets.existingSecret -}}
{{- end -}}

{{- define "openpanel.configMapName" -}}
{{- printf "%s-config" (include "openpanel.fullname" .) -}}
{{- end -}}

{{/*
DATABASE_URL — either the bundled Postgres subchart's in-cluster service, or
externalPostgresql. Matches the shape apps/api/src/config/env.ts expects
(a standard postgres:// URL; packages/db parses it, this chart only builds it).
*/}}
{{- define "openpanel.databaseUrl" -}}
{{- if .Values.postgresql.enabled -}}
{{- $host := printf "%s-postgresql" .Release.Name -}}
{{- $user := .Values.postgresql.auth.username -}}
{{- $db := .Values.postgresql.auth.database -}}
postgresql://{{ $user }}:$(POSTGRES_PASSWORD)@{{ $host }}:5432/{{ $db }}?schema=public
{{- else -}}
{{- $e := .Values.externalPostgresql -}}
{{- $sslmode := "" -}}
{{- if $e.sslmode }}{{ $sslmode = printf "?sslmode=%s&schema=%s" $e.sslmode $e.schema }}{{ else }}{{ $sslmode = printf "?schema=%s" $e.schema }}{{ end -}}
postgresql://{{ $e.user }}:$(POSTGRES_PASSWORD)@{{ $e.host }}:{{ $e.port }}/{{ $e.database }}{{ $sslmode }}
{{- end -}}
{{- end -}}

{{/*
DATABASE_URL_DIRECT — Prisma's directUrl (schema.prisma), used for migrations.
Defaults to the same host as DATABASE_URL; only diverges when the pooled host
is set to a pgbouncer/RDS Proxy endpoint and externalPostgresql.directHost
points at the real primary.
*/}}
{{- define "openpanel.databaseUrlDirect" -}}
{{- if .Values.postgresql.enabled -}}
{{- include "openpanel.databaseUrl" . -}}
{{- else -}}
{{- $e := .Values.externalPostgresql -}}
{{- $host := default $e.host $e.directHost -}}
{{- $port := default $e.port $e.directPort -}}
{{- $sslmode := "" -}}
{{- if $e.sslmode }}{{ $sslmode = printf "?sslmode=%s&schema=%s" $e.sslmode $e.schema }}{{ else }}{{ $sslmode = printf "?schema=%s" $e.schema }}{{ end -}}
postgresql://{{ $e.user }}:$(POSTGRES_PASSWORD)@{{ $host }}:{{ $port }}/{{ $e.database }}{{ $sslmode }}
{{- end -}}
{{- end -}}

{{/*
REDIS_URL
*/}}
{{- define "openpanel.redisUrl" -}}
{{- if .Values.redis.enabled -}}
{{- $host := printf "%s-redis-master" .Release.Name -}}
{{- if .Values.redis.auth.enabled -}}
redis://default:$(REDIS_PASSWORD)@{{ $host }}:6379
{{- else -}}
redis://{{ $host }}:6379
{{- end -}}
{{- else -}}
{{- $e := .Values.externalRedis -}}
{{- $scheme := ternary "rediss" "redis" $e.tls -}}
{{- if or $e.password $e.existingSecret -}}
{{ $scheme }}://default:$(REDIS_PASSWORD)@{{ $e.host }}:{{ $e.port }}
{{- else -}}
{{ $scheme }}://{{ $e.host }}:{{ $e.port }}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
CLICKHOUSE_URL
*/}}
{{- define "openpanel.clickhouseUrl" -}}
{{- if .Values.clickhouse.enabled -}}
{{- $host := printf "%s-clickhouse" .Release.Name -}}
http://{{ .Values.clickhouse.auth.username }}:$(CLICKHOUSE_PASSWORD)@{{ $host }}:8123/openpanel
{{- else -}}
{{- $e := .Values.externalClickhouse -}}
{{- $scheme := ternary "https" "http" $e.secure -}}
{{ $scheme }}://{{ $e.user }}:$(CLICKHOUSE_PASSWORD)@{{ $e.host }}:{{ $e.httpPort }}/{{ $e.database }}
{{- end -}}
{{- end -}}

{{/*
KAFKA_BROKERS
*/}}
{{- define "openpanel.kafkaBrokers" -}}
{{- if .Values.redpanda.enabled -}}
{{/*
The redpanda chart's internal Kafka listener Service defaults its name to
plain `.Release.Name` (redpanda.Fullname in its generated _helpers.go.tpl),
not `<release>-redpanda` the way Bitnami's common.names.fullname would — it
only appends the chart name when redpanda.fullnameOverride is set, which this
chart leaves unset. Verified against redpanda chart 5.10.7.
*/}}
{{- printf "%s:9093" .Release.Name -}}
{{- else -}}
{{- .Values.externalKafka.brokers -}}
{{- end -}}
{{- end -}}

{{/*
API_URL_SSR — the in-cluster URL the dashboard's SSR calls the api on, never
through the Ingress (same reasoning as self-hosting/.env.template's
API_URL_SSR: a proxy in front of the public URL can block server-to-server
calls).
*/}}
{{- define "openpanel.apiUrlSsr" -}}
{{- printf "http://%s-api:%d" (include "openpanel.fullname" .) (.Values.api.port | int) -}}
{{- end -}}

{{/*
Password secretKeyRef sources for the three datastores, each returning
"<secretName>|<key>" (Helm templates have no multi-return, so callers split on
"|" — none of the inputs here can themselves contain one).

Order of precedence, same shape for all three:
  1. bundled subchart enabled -> its own generated Secret
  2. external*.existingSecret set -> that Secret, existingSecretPasswordKey
  3. otherwise -> this chart's own Secret (openpanel.secretName), holding the
     plaintext value copied from external*.password by templates/secret.yaml
*/}}
{{- define "openpanel.postgresPasswordRef" -}}
{{- if .Values.postgresql.enabled -}}
{{- printf "%s-postgresql|password" .Release.Name -}}
{{- else if .Values.externalPostgresql.existingSecret -}}
{{- printf "%s|%s" .Values.externalPostgresql.existingSecret .Values.externalPostgresql.existingSecretPasswordKey -}}
{{- else -}}
{{- printf "%s|POSTGRES_PASSWORD" (include "openpanel.secretName" .) -}}
{{- end -}}
{{- end -}}

{{/*
Renders the literal string "true" or "false" — used in an `eq` comparison
below, so callers never have to coerce a possibly-non-boolean truthy value
(`or` returns its first truthy argument verbatim, not a bool).
*/}}
{{- define "openpanel.redisAuthEnabled" -}}
{{- if .Values.redis.enabled -}}
{{- .Values.redis.auth.enabled -}}
{{- else -}}
{{- or .Values.externalRedis.password .Values.externalRedis.existingSecret | not | not -}}
{{- end -}}
{{- end -}}

{{- define "openpanel.redisPasswordRef" -}}
{{- if .Values.redis.enabled -}}
{{- printf "%s-redis|redis-password" .Release.Name -}}
{{- else if .Values.externalRedis.existingSecret -}}
{{- printf "%s|%s" .Values.externalRedis.existingSecret .Values.externalRedis.existingSecretPasswordKey -}}
{{- else -}}
{{- printf "%s|REDIS_PASSWORD" (include "openpanel.secretName" .) -}}
{{- end -}}
{{- end -}}

{{- define "openpanel.clickhousePasswordRef" -}}
{{- if .Values.clickhouse.enabled -}}
{{- printf "%s-clickhouse|admin-password" .Release.Name -}}
{{- else if .Values.externalClickhouse.existingSecret -}}
{{- printf "%s|%s" .Values.externalClickhouse.existingSecret .Values.externalClickhouse.existingSecretPasswordKey -}}
{{- else -}}
{{- printf "%s|CLICKHOUSE_PASSWORD" (include "openpanel.secretName" .) -}}
{{- end -}}
{{- end -}}

{{/*
The env entries every api/worker/migrations container needs for the
datastores: the raw password(s) first (via secretKeyRef, from wherever
openpanel.*PasswordRef resolves), then the composed URL that references them
with Kubernetes' $(VAR) dependent-variable expansion — which only applies to
env[].value, never to envFrom — so the composed URL is never written into any
Secret object, bundled or external.
*/}}
{{- define "openpanel.datastoreEnv" -}}
{{- $pgRef := splitList "|" (include "openpanel.postgresPasswordRef" .) -}}
- name: POSTGRES_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ index $pgRef 0 }}
      key: {{ index $pgRef 1 }}
- name: DATABASE_URL
  value: {{ include "openpanel.databaseUrl" . | quote }}
- name: DATABASE_URL_DIRECT
  value: {{ include "openpanel.databaseUrlDirect" . | quote }}
{{- if (include "openpanel.redisAuthEnabled" . | trim | eq "true") }}
{{- $redisRef := splitList "|" (include "openpanel.redisPasswordRef" .) }}
- name: REDIS_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ index $redisRef 0 }}
      key: {{ index $redisRef 1 }}
{{- end }}
- name: REDIS_URL
  value: {{ include "openpanel.redisUrl" . | quote }}
{{- $chRef := splitList "|" (include "openpanel.clickhousePasswordRef" .) }}
- name: CLICKHOUSE_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ index $chRef 0 }}
      key: {{ index $chRef 1 }}
- name: CLICKHOUSE_URL
  value: {{ include "openpanel.clickhouseUrl" . | quote }}
{{- end -}}

{{/*
KAFKA_SASL_PASSWORD, only when externalKafka.sasl.enabled — KAFKA_SASL_USERNAME
and the rest of the SASL config are plain (non-secret) ConfigMap entries
(see templates/configmap.yaml), since apps/api/src/config/env.ts reads this
one as its own var rather than composing it into KAFKA_BROKERS.
*/}}
{{- define "openpanel.kafkaSaslEnv" -}}
{{- if .Values.externalKafka.sasl.enabled }}
{{- $secretName := .Values.externalKafka.sasl.existingSecret | default (include "openpanel.secretName" .) }}
{{- $secretKey := .Values.externalKafka.sasl.existingSecret | ternary .Values.externalKafka.sasl.existingSecretPasswordKey "KAFKA_SASL_PASSWORD" }}
- name: KAFKA_SASL_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ $secretName }}
      key: {{ $secretKey }}
{{- end -}}
{{- end -}}

{{/*
NetworkPolicy egress rules to the datastores: a bundled subchart's pod
selector when enabled, else networkPolicy.externalCidrs on the relevant port.
Shared by api/worker/migrations — the components that talk to datastores
directly (the dashboard only ever calls the api, see "openpanel.dashboardEgress").
*/}}
{{- define "openpanel.datastoreEgress" -}}
{{- if .Values.postgresql.enabled }}
- to:
    - podSelector:
        matchLabels:
          app.kubernetes.io/instance: {{ .Release.Name }}
          app.kubernetes.io/name: postgresql
  ports:
    - protocol: TCP
      port: 5432
{{- else }}
- to:
    {{- range .Values.networkPolicy.externalCidrs }}
    - ipBlock:
        cidr: {{ . }}
    {{- end }}
  ports:
    - protocol: TCP
      port: {{ .Values.externalPostgresql.port }}
{{- end }}
{{- if .Values.redis.enabled }}
- to:
    - podSelector:
        matchLabels:
          app.kubernetes.io/instance: {{ .Release.Name }}
          app.kubernetes.io/name: redis
  ports:
    - protocol: TCP
      port: 6379
{{- else }}
- to:
    {{- range .Values.networkPolicy.externalCidrs }}
    - ipBlock:
        cidr: {{ . }}
    {{- end }}
  ports:
    - protocol: TCP
      port: {{ .Values.externalRedis.port }}
{{- end }}
{{- if .Values.clickhouse.enabled }}
- to:
    - podSelector:
        matchLabels:
          app.kubernetes.io/instance: {{ .Release.Name }}
          app.kubernetes.io/name: clickhouse
  ports:
    - protocol: TCP
      port: 8123
{{- else }}
- to:
    {{- range .Values.networkPolicy.externalCidrs }}
    - ipBlock:
        cidr: {{ . }}
    {{- end }}
  ports:
    - protocol: TCP
      port: {{ .Values.externalClickhouse.httpPort }}
{{- end }}
{{- if .Values.redpanda.enabled }}
# Redpanda's own chart builds its pod labels through a generated Go-template
# helper library with upgrade-aware lookup logic, not the
# app.kubernetes.io/name+instance convention Bitnami's charts use above —
# matching it exactly here would mean depending on that internal, versioned
# scheme. Scoped to the namespace + Kafka port instead: less precise (any
# pod in-namespace on 9093, not only Redpanda's), still real lockdown, and
# it survives a Redpanda chart upgrade that reshapes its labels.
- to:
    - podSelector: {}
  ports:
    - protocol: TCP
      port: 9093
{{- else }}
- to:
    {{- range .Values.networkPolicy.externalCidrs }}
    - ipBlock:
        cidr: {{ . }}
    {{- end }}
  ports:
    - protocol: TCP
      port: {{ .Values.networkPolicy.kafkaPort }}
{{- end }}
{{- end -}}

{{/*
DNS egress — every pod needs this to resolve the Service/external hostnames
above. kube-system + port 53 is the one selector that is portable across
CoreDNS/kube-dns without guessing a `k8s-app` label value.
*/}}
{{- define "openpanel.dnsEgress" -}}
- to:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: kube-system
  ports:
    - protocol: UDP
      port: 53
    - protocol: TCP
      port: 53
{{- end -}}

{{/*
Migrations run as a pre-install/pre-upgrade hook (an Argo CD PreSync hook
under GitOps) only when every datastore is external. A hook runs before the
release's other resources exist, so with a bundled subchart it would wait for
a database that is only created once it finishes. With any bundled datastore
they run as a plain Job, named after the api image because a Job's pod
template is immutable, and api/worker pods restart until the schema exists.
migrations.mode "hook" or "job" overrides the choice.
*/}}
{{- define "openpanel.migrationsAsHook" -}}
{{- $mode := .Values.migrations.mode | default "auto" -}}
{{- $bundled := or .Values.postgresql.enabled .Values.redis.enabled .Values.clickhouse.enabled .Values.redpanda.enabled -}}
{{- if or (eq $mode "hook") (and (eq $mode "auto") (not $bundled)) -}}
true
{{- end -}}
{{- end -}}

{{- define "openpanel.migrationsJobName" -}}
{{- if include "openpanel.migrationsAsHook" . -}}
{{- printf "%s-migrations" (include "openpanel.fullname" .) -}}
{{- else -}}
{{- printf "%s-migrations-%s" (include "openpanel.fullname" .) (include "openpanel.apiImage" . | sha256sum | trunc 8) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{/*
Hook annotations for a migrations resource; nothing in job mode.
Usage: include "openpanel.migrationsHookAnnotations" (dict "context" . "weight" -5)
*/}}
{{- define "openpanel.migrationsHookAnnotations" -}}
{{- if include "openpanel.migrationsAsHook" .context }}
helm.sh/hook: pre-install,pre-upgrade
helm.sh/hook-weight: {{ .weight | quote }}
helm.sh/hook-delete-policy: {{ .deletePolicy | default "before-hook-creation" }}
{{- end }}
{{- end -}}

{{/*
The ConfigMap, Secret and ServiceAccount the migrations Job reads. In hook mode
the release's own ones do not exist yet on first install, so the Job gets hook
copies created before it (templates/migrations/hook-resources.yaml).
*/}}
{{- define "openpanel.migrationsConfigMapName" -}}
{{- if include "openpanel.migrationsAsHook" . -}}
{{- printf "%s-migrations-config" (include "openpanel.fullname" .) -}}
{{- else -}}
{{- include "openpanel.configMapName" . -}}
{{- end -}}
{{- end -}}

{{- define "openpanel.migrationsSecretName" -}}
{{- if and (include "openpanel.migrationsAsHook" .) (not .Values.secrets.existingSecret) -}}
{{- printf "%s-migrations-secrets" (include "openpanel.fullname" .) -}}
{{- else -}}
{{- include "openpanel.secretName" . -}}
{{- end -}}
{{- end -}}

{{- define "openpanel.migrationsServiceAccountName" -}}
{{- if and (include "openpanel.migrationsAsHook" .) .Values.serviceAccount.create -}}
{{- printf "%s-migrations" (include "openpanel.fullname" .) -}}
{{- else -}}
{{- include "openpanel.serviceAccountName" . -}}
{{- end -}}
{{- end -}}

{{/*
host:port of each bundled datastore, which the migrations Job waits for.
*/}}
{{- define "openpanel.bundledDatastoreEndpoints" -}}
{{- $endpoints := list -}}
{{- if .Values.postgresql.enabled }}{{ $endpoints = append $endpoints (printf "%s-postgresql:5432" .Release.Name) }}{{ end -}}
{{- if .Values.redis.enabled }}{{ $endpoints = append $endpoints (printf "%s-redis-master:6379" .Release.Name) }}{{ end -}}
{{- if .Values.clickhouse.enabled }}{{ $endpoints = append $endpoints (printf "%s-clickhouse:8123" .Release.Name) }}{{ end -}}
{{- if .Values.redpanda.enabled }}{{ $endpoints = append $endpoints (include "openpanel.kafkaBrokers" .) }}{{ end -}}
{{- join " " $endpoints -}}
{{- end -}}

{{/*
Egress on 443 to anywhere for the api and worker: email, OAuth, AI providers,
Slack and webhooks all call out over HTTPS.
*/}}
{{- define "openpanel.externalHttpsEgress" -}}
{{- if .Values.networkPolicy.allowExternalHttps }}
- to:
    - ipBlock:
        cidr: 0.0.0.0/0
    - ipBlock:
        cidr: ::/0
  ports:
    - protocol: TCP
      port: 443
{{- end }}
{{- end -}}
