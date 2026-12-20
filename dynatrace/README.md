# Dynatrace seed

`seed.sh` fills a Dynatrace SaaS test tenant with telemetry that is known to be read and telemetry that is known to be unread. [`ground-truth.yaml`](ground-truth.yaml) lists what a tvt scan of that tenant should conclude. Together they are the only way to rebuild the tenant tvt's Dynatrace fixtures were captured from.

The script writes to the tenant. Run it only against a trial or test tenant, never a customer's.

## What it creates

Everything is named so it is easy to find and remove: metric keys start with `tvt.seed.`, log sources with `tvt-seed-`, and every object's name starts with `tvt seed`.

| Command | What it sends or creates |
| --- | --- |
| `ingest [N]` | N rounds, 60 seconds apart (default 1). Each round is 238 metric lines over 8 metric keys and 160 log records: 150 DEBUG records from `tvt-seed-debug` and 10 INFO records from `tvt-seed-audit`, both with `service.name` `tvt-seed-shop` |
| `readers` | A Davis anomaly detector (`tvt seed: checkout errors high`), a platform SLO (`tvt seed checkout success`), a Dashboard (`tvt seed dashboard`) and a Notebook (`tvt seed notebook`). With a classic token, also a classic dashboard (`tvt seed classic`) |
| `queries` | Three ad hoc metric queries (DQL `timeseries`), so the query log holds a read that no dashboard or alert explains. Metric queries are not billed. The script sends no log, span or event query |
| `all [N]` | `readers`, then `ingest N`, then `queries` |
| `check` | Prints what is set and how much a round would send. Sends nothing |

The eight metric keys and two log sources, with the class each should get and why, are in `ground-truth.yaml`.

`readers` looks for each object by name first and skips the ones that exist, so it is safe to run again. `ingest` adds new data points and log records on every run.

## Environment values

The script reads its settings from the environment only. Nothing is read from a file, and no value belongs in this repo.

| Variable | Needed | What it is |
| --- | --- | --- |
| `DT_ENVIRONMENT` | Yes | The bare environment id: the `abc12345` in `abc12345.apps.dynatrace.com`. Not a URL |
| `DT_SEED_PLATFORM_TOKEN` | Yes, for everything but `check` | A platform token that can write. See below |
| `DT_SEED_API_TOKEN` | No | A classic access token with `ReadConfig` and `WriteConfig`, for the classic dashboard only |

### The write token

`DT_SEED_PLATFORM_TOKEN` must be a platform token with write scopes. The read-only token tvt scans with cannot run the seed, and the seed never uses it. Keep the two apart, so a scan can never write and the seed token can be revoked on its own.

Scopes, as listed at the top of `seed.sh`:

- Ingest: `openpipeline:metrics:ingest`, `openpipeline:logs:ingest`
- Settings (the anomaly detector): `settings:objects:read`, `settings:objects:write`, `settings:schemas:read`
- SLO: `slo:slos:read`, `slo:slos:write`
- Dashboard and Notebook: `document:documents:read`, `document:documents:write`
- Queries: `storage:metrics:read`, `storage:buckets:read`, `storage:logs:read`

Without `DT_SEED_API_TOKEN` the classic dashboard is skipped and reported, and `tvt.seed.classic_only.queue_depth` has no reader. Some tenants cannot create classic tokens at all. `ground-truth.yaml` gives the expected class for both cases.

## Run it

```sh
export DT_ENVIRONMENT=abc12345        # your test tenant's id
export DT_SEED_PLATFORM_TOKEN=...     # set it in your shell, never in a file here

dynatrace/seed.sh check               # sends nothing
dynatrace/seed.sh all 30              # readers, 30 ingest rounds (about 30 minutes), queries
```

It needs `curl` and `jq`. Each call prints its HTTP status, and the response body when it fails. A failed call fails the run. No token is printed.

Requests go to `{env}.apps.dynatrace.com`, and to `{env}.live.dynatrace.com` for the classic dashboard only. Metric ingest, log ingest and settings use the classic API passthrough on the apps host (`/platform/classic/environment-api/v2`), which accepts a platform token.

## What a scan of the seeded tenant sees

Recorded in [tvt ADR 0015](https://github.com/opsmastery/tvt/blob/main/docs/adr/0015-dynatrace-on-a-platform-only-tenant.md):

- The Dashboard and the Notebook are created private to the user who owns the seed token. A scan sees them only with a token of the same user, or after they are shared.
- The anomaly detector's evaluations show up in the query log as queries. They are the detector's reads, not a person's.
- The seeded logs are not judged yet. Reading them back is a billed query.

## Tear it down

The script has no teardown command. Remove the seed by hand, signed in as the user who owns the seed token:

1. Delete the anomaly detector `tvt seed: checkout errors high` (settings schema `builtin:davis.anomaly-detectors`).
2. Delete the SLO `tvt seed checkout success`.
3. Delete the Dashboard `tvt seed dashboard` and the Notebook `tvt seed notebook`.
4. If the classic dashboard was created, delete `tvt seed classic`.
5. Revoke the seed token, and the classic token if one was made.

The ingested metrics and log records cannot be removed by the script. They stop growing when the seed stops running and leave with the tenant's retention. On a trial tenant, the simplest teardown is to let the trial end after revoking the tokens.

After a teardown, `seed.sh all` rebuilds the same objects, since `readers` creates whatever it does not find.
