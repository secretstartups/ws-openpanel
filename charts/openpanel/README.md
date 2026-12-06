# openpanel

A Helm chart for [OpenPanel](https://openpanel.dev) — the api (`ROLE=api|worker`),
the dashboard, and the migrations that run before either serves traffic.

This chart is built directly from this repo's own deployable units
(`apps/api/Dockerfile`, `apps/start/Dockerfile`, `apps/api/src/config/env.ts`,
`packages/core/src/modules/health/health.routes.ts`) rather than maintained
separately from them — see `docs/OPS_DEPLOY_MIGRATION.md` for the production
topology (one image, `ROLE`-driven) this chart's `api`/`worker` split mirrors,
and `self-hosting/docker-compose.template.yml` for the single-host equivalent
this chart replaces for a Kubernetes install.

> The value tables below are generated from the `## @param` comments in
> `values.yaml`; run `helm-docs` after changing a value's comment to keep
> them in sync rather than hand-editing this file.

## Prerequisites

- Kubernetes 1.26+
- Helm 3.14+ (for `values.schema.json` `if`/`then` validation)
- A Postgres, Redis, ClickHouse and Kafka-compatible (Redpanda) cluster —
  either your own (recommended for anything beyond evaluation; see
  **External datastores** below) or this chart's bundled subcharts
- An Ingress controller if `ingress.enabled: true` (nginx by default; see
  **Ingress** below for other controllers)

## Quick start — bundled datastores (evaluation only)

```bash
helm dependency build charts/openpanel
helm install openpanel charts/openpanel \
  --namespace openpanel --create-namespace \
  --set postgresql.enabled=true \
  --set redis.enabled=true \
  --set clickhouse.enabled=true \
  --set redpanda.enabled=true \
  --set postgresql.auth.password=$(openssl rand -base64 24) \
  --set clickhouse.auth.password=$(openssl rand -base64 24) \
  --set secrets.cookieSecret=$(openssl rand -base64 32) \
  --set config.apiUrl=https://analytics.example.com/api \
  --set config.dashboardUrl=https://analytics.example.com \
  --set ingress.enabled=true \
  --set ingress.host=analytics.example.com \
  --set ingress.tls.enabled=true \
  --set ingress.tls.secretName=openpanel-tls
```

The bundled Redpanda is a **single broker, no replication** — fine for
trying OpenPanel out, not for anything where losing events on a node failure
matters. See `examples/values-external-production.yaml` for a real
production starting point.

## Production — external datastores

Point the chart at datastores you already run (managed Postgres, Redis,
ClickHouse, and a real Kafka or Redpanda cluster):

```yaml
postgresql:
  enabled: false
externalPostgresql:
  host: postgres.example.internal
  password: "..." # or externalPostgresql.existingSecret

redis:
  enabled: false
externalRedis:
  host: redis.example.internal

clickhouse:
  enabled: false
externalClickhouse:
  host: clickhouse.example.internal
  password: "..."

redpanda:
  enabled: false
externalKafka:
  brokers: "kafka-0.example.internal:9092,kafka-1.example.internal:9092"
```

`examples/values-external-production.yaml` is a complete starting file in
this shape (with placeholder hosts — copy it, don't apply it as-is).

```bash
helm install openpanel charts/openpanel -f my-values.yaml \
  --namespace openpanel --create-namespace
```

## What gets deployed

| Resource | Purpose |
|---|---|
| `Deployment <release>-api` | `ROLE=api` — HTTP only (SDK ingest, tRPC, REST) |
| `Deployment <release>-worker-<pool>` | `ROLE=worker` — one per entry in `worker.pools` (default: one pool, every queue) |
| `Deployment <release>-dashboard` | The Node/Nitro dashboard |
| `Job <release>-migrations` (Helm hook) | `prisma migrate deploy` + the ClickHouse code migrations, before any api/worker pod rolls |
| `Secret`/`ConfigMap` | App config, split by sensitivity — see **Secrets** |
| `NetworkPolicy` (4) | Egress-only lockdown per component — see **Network policy** |
| `Ingress` (optional) | Path-routed: `ingress.apiPath` → api, `/` → dashboard |
| `PodDisruptionBudget`, `HorizontalPodAutoscaler` (optional, per component) | |
| `PodMonitor` (optional) | Prometheus Operator; scrapes `/metrics` on api + every worker pool |

No component in this chart is a StatefulSet — api/worker/dashboard are
stateless, all state lives in the datastores.

### Worker pools

`worker.pools` is a map, not a single Deployment, matching
`docs/OPS_DEPLOY_MIGRATION.md`'s production fleet: a dedicated `events` pool
(the Kafka consumer) can run separately from the general BullMQ pool, each
with its own `ENABLED_QUEUES`, replica count and resources:

```yaml
worker:
  pools:
    default:
      enabledQueues: "" # every registered queue, including events
      replicas: 2
    events:
      enabledQueues: "events"
      replicas: 2
```

An unknown queue name fails the pod's boot loudly (`apps/api/src/config/env.ts`)
rather than running an idle worker — if a pool's `enabledQueues` has a typo,
that Deployment will CrashLoopBackOff with the exact accepted list in its logs.

### Probes

Mapped from `packages/core/src/modules/health/health.routes.ts`:

| Probe | Path | What it checks |
|---|---|---|
| `startupProbe` (api, worker) | `/healthcheck` | Deep: Postgres + Redis + ClickHouse reachable. Generous `failureThreshold` so a cold datastore doesn't crash-loop the pod. |
| `livenessProbe` (api, worker) | `/healthz/live` | Process is alive, nothing else. |
| `readinessProbe` (api, worker) | `/healthz/ready` | Drain-aware — stops receiving traffic once the process starts shutting down, without failing liveness. |
| all three (dashboard) | `/api/healthcheck` | The dashboard's own equivalent. |

## Secrets

Everything secret-shaped lives in one Secret (`<release>-secrets`, or
`secrets.existingSecret` to bring your own with the same keys) — see
`templates/secret.yaml` for the exact key list. `secrets.cookieSecret` has no
default; leaving it empty fails the chart render (`values.schema.json`), it
does not boot with an empty session key.

**Datastore passwords are never written into a URL inside the Secret.**
`DATABASE_URL`/`REDIS_URL`/`CLICKHOUSE_URL` are assembled per-pod from two
`env` entries — the raw password via `secretKeyRef` (from a bundled
subchart's own generated Secret, an `external*.existingSecret`, or this
chart's Secret) followed by the composed URL using Kubernetes'
`$(VAR_NAME)` dependent-variable expansion — so rotating a password only
ever means rotating one Secret key, in one place, never a composed string.

The dashboard does **not** receive any datastore credential: it only ever
calls the api (tRPC), and the egress NetworkPolicy below blocks it from
reaching Postgres/Redis/ClickHouse/Kafka regardless.

## Network policy

`networkPolicy.enabled` (default `true`) is **egress-focused on purpose**.
Ingress is left unrestricted because an Ingress controller's pod identity
varies too much across clusters to default safely — getting it wrong
silently breaks every request, which is worse than no policy. If you need
ingress-side restriction, add a policy matching your controller's labels.

Egress is default-deny except DNS and the configured datastores:
`networkPolicy.externalCidrs` (default `0.0.0.0/0`, i.e. unrestricted by IP)
narrows the external-datastore rules to your VPC/managed-service CIDR when
set — the chart can't guess that CIDR, so it doesn't restrict it by default.

The api and worker may also reach any address on 443
(`networkPolicy.allowExternalHttps`, default `true`): email, OAuth, AI
providers, Slack and webhooks all call out over HTTPS.

## Ingress

The default assumes **ingress-nginx**: `ingress.nginxRewrite: true` adds the
`rewrite-target`/`use-regex` annotations that strip `ingress.apiPath` before
proxying to the api, which expects to serve from path root (the same thing
`self-hosting/caddy/Caddyfile.template`'s `handle_path /api*` does for the
compose-based install). On another controller, set `nginxRewrite: false` and
add your controller's own prefix-strip annotation/middleware to
`ingress.annotations` — without one, the api receives the unstripped
`/api/...` path and 404s. On Traefik, `ingress.traefikStripPrefix: true` renders
and attaches that Middleware for you.

## Migrations

The migrations Job runs `prisma migrate deploy` then the ClickHouse code
migrations (`packages/db/scripts/migrate-code.ts`). Both are safe to rerun
from any point (`IF NOT EXISTS`/retried-on-failure), which is also why
`AUTOMATIC_MIGRATIONS` is forced to `false` on every api/worker pod: the Job
owns migrations, so a replica never races it.

How it runs depends on `migrations.mode`:

- **`auto`** (default): a hook when every datastore is external, a plain Job
  when any bundled subchart is enabled.
- **`hook`**: a `pre-install,pre-upgrade` hook (a `PreSync` hook under Argo
  CD) that completes before any api/worker pod is rolled. On first install
  the release's ConfigMap, Secret and ServiceAccount don't exist yet, so it
  reads hook copies of them (`templates/migrations/hook-resources.yaml`),
  created just before it.
- **`job`**: a regular Job named after the api image (a Job's pod template is
  immutable, so a new image gets a new Job). An init container waits for the
  bundled datastores, and api/worker pods restart until the schema exists.
  A hook can't be used here: it would run before the bundled datastores are
  created.

Under Argo CD a `PreSync` hook runs on every sync, not only on install or
upgrade. That is fine because the migrations are idempotent.

The ClickHouse code migrations write a `.sql` dump beside each migration
file, so the Job copies that directory into an `emptyDir` to keep the root
filesystem read-only.

A failed hook Job is kept (not deleted) so `kubectl logs job/<release>-migrations`
works while you fix the problem; it's cleaned up on the next attempt.

## Deploying with WorkShop

`.workshop/chart.yaml` at the repository root tells WorkShop how this chart is
built, published and deployed:

- **Images**: two WorkShop services build the images on every push to `main`
  into `registry.secretstartups.io/secretstartups/`: `openpanel-api` (from
  `apps/api/Dockerfile`; it also runs the worker and migrations) and
  `openpanel-dashboard` (from `apps/start/Dockerfile`). They are build-only:
  attached to no environment. Both images share `image.tag`, so build them
  from the same commit.
- **Publishing**: the chart is a Helm chart component of the WorkShop
  project. Publishing a version runs `helm dependency build`, `helm lint`
  and `helm template` with `ci/bundled-deps-values.yaml`, then pushes the
  chart to the registry as an OCI artifact and registers the version in the
  Library.
- **Releases**: a chart release deploys a Library version into an
  environment through Argo CD. WorkShop sets `image.apiRepository`,
  `image.dashboardRepository` and `image.tag` from the services' latest
  images, and adds `{name: workshop-registry}` to `image.pullSecrets`. Put
  passwords and other secrets in the release's credential secrets, never in
  its values: values are committed to the cluster's manifests repository.
- **Tests**: after a deploy WorkShop renders this chart's `helm.sh/hook: test`
  pods (`templates/tests/`) with the release's values and runs them. Argo CD
  skips test hooks, so `helm test` itself can't be used.

For a development environment, start from `ci/bundled-deps-values.yaml` and
set `config.apiUrl`, `config.dashboardUrl` and `ingress` for the environment.
On k3s, the cluster's Traefik serves ingress: set `ingress.className: traefik`,
`ingress.nginxRewrite: false` and `ingress.traefikStripPrefix: true`.

## Values

See `values.yaml` for the full, commented list — the sections above cover
the parts that need more than a one-line comment. Key ones to set before any
real install: `config.apiUrl`, `config.dashboardUrl`, `secrets.cookieSecret`,
and either the `postgresql`/`redis`/`clickhouse`/`redpanda` bundled subcharts
or their `external*` equivalents.

## Verifying a change to this chart

```bash
helm lint charts/openpanel -f charts/openpanel/examples/values-external-production.yaml
helm dependency build charts/openpanel
helm template openpanel charts/openpanel -f charts/openpanel/ci/bundled-deps-values.yaml

# End-to-end, in a disposable kind cluster:
kind create cluster
helm install openpanel charts/openpanel -f charts/openpanel/ci/bundled-deps-values.yaml \
  --namespace openpanel --create-namespace --wait --timeout 10m
kubectl logs -n openpanel job/openpanel-migrations
helm test openpanel -n openpanel
```

`.github/workflows/helm-chart.yml` runs the same shape of checks (`ct lint`,
`ct install` in a `kind` cluster, plus a `helm lint`/`helm template` pass
against the external-datastore example) on every PR touching this chart.
