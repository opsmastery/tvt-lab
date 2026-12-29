# tvt-lab

A Podman-based Grafana stack seeded with **known telemetry waste** and **known dependencies**. [Telemetry Value Tracker](../tvt) is developed and tested against it. [`ground-truth.yaml`](ground-truth.yaml) lists what tvt should conclude about every signal.

## What's in it

| Service | Port | Role |
| --- | --- | --- |
| Grafana 12 (OSS) | 3000 | *Shop Overview* (viewed), *Legacy Queue* (never viewed), *Alertmanager Health* (viewed) and ten *Claude Code* dashboards on Tempo (below) |
| Prometheus 3.5 | 9090 | 10s scrapes, query log on, recording and alerting rules |
| Loki 3.5 | 3100 | Shop log streams, a ruler alert on the audit stream, volume API on |
| Alertmanager | 9093 | Receives alerts, routes them nowhere |
| node-exporter | 9100 | Hundreds of metrics, two of them used |
| shop | 8080 | Seeded Python app: used, alert-only, stale and wasted metrics, plus info/debug/audit logs |
| Fluent Bit 5.2 | | Tails the shop's debug log file and ships it to Loki: the lab's second log pipeline (tvt S7) |
| OTel Collector 0.165 | 4317, 4318 | Receives the synthetic coding agent's OTLP: metrics to Prometheus, logs to Loki, traces to nop (tvt S7). Ports 4317 (gRPC) and 4318 (HTTP) are a separate `otlp/claude` receiver for Claude Code's traces, published on all interfaces |
| genai-agent | | Synthetic coding-agent telemetry on the GenAI conventions, every content flag on; all made up (tvt S7) |
| viewer | | Replays Shop Overview panel queries through Grafana with dashboard/panel headers, plus occasional ad hoc queries |
| Tempo 2.10 | 3200 | Trace backend for Claude Code's own spans (otelcol `traces/claude`, OTLP on host ports 4317/4318) and a copy of the shop's request spans (`TEMPO_TRACES_URL`). Not scraped, not shipped to Loki: no series or streams in ground truth |
| Mimir 2.16 | 9009 | Optional (`make up-mimir`): remote-write target, cardinality API, query-frontend logging |

## Run it

You need Podman 5+ and a compose provider (`podman compose` uses docker-compose or podman-compose). On macOS, give the Podman machine at least 4 GB of memory:

```sh
podman machine init --memory 6144 --cpus 4   # first time only
podman machine start
make up          # or: make up-mimir
make validate    # check the Prometheus, Loki and Alertmanager configs with their own tools
make check-live  # check the running stack loaded every rule and Grafana alert in the repo
```

Leave it running. tvt's confidence model wants **30 days** of history, and Prometheus and Loki keep 45. `make down` stops the stack and keeps the data. `make reset` deletes it.

On macOS, run `make autostart` once. It enables `podman-restart.service` in the Podman VM, so the containers come back whenever the VM boots, and installs a LaunchAgent that starts the VM at login. Sleep still pauses the VM and leaves gaps in the history, so keep the Mac awake while it's on power (System Settings > Battery > Options > "Prevent automatic sleeping when the display is off"). `make autostart-off` removes the LaunchAgent.

The usage logs tvt reads land in `./lab-logs` (gitignored), live: Prometheus writes its query log to `lab-logs/prometheus/query.log` (a bind mount), and Loki and Mimir write their own logs to `lab-logs/loki.log` and `lab-logs/mimir.log` through Podman's `k8s-file` log driver (CRI format; Podman truncates each at 1 GB, about three months of Loki). tvt must read these live files: each scan sends a probe query and checks that it shows up, or that log counts as 0% coverage. Grafana's file log stays on its data volume; `make export-logs` copies `grafana.log*` into `./lab-logs` for `--grafana-log`. Run compose through `make` (it sets `LAB_LOGS`, the absolute path compose's logging options need).

On Linux with SELinux enforcing, add `:Z` to the bind mounts in `compose.yaml`.

## Point tvt at it

```sh
make export-logs
tvt scan --grafana http://localhost:3000 --prom http://localhost:9090 --loki http://localhost:3100 \
  --prom-query-log lab-logs/prometheus/query.log --loki-query-log lab-logs/loki.log \
  --grafana-log 'lab-logs/grafana.log*'
# Mimir profile: --mimir http://localhost:9009 --mimir-query-log lab-logs/mimir.log instead of --prom
```

Grafana starts as `admin`/`admin` and is reachable from your network, so change the password. The viewer service signs in too, so first put the new login in `.env`, in single quotes:

```sh
GRAFANA_AUTH='admin:<new password>'
```

Then change the password in Grafana (**Profile → Change password**) and run `make up` to restart the viewer with it. `make check-live` doesn't read `.env`: pass it a service-account token as `GRAFANA_TOKEN`. `make reset` deletes Grafana's data, which brings back `admin`/`admin`.

For the Grafana API, create a Viewer service account under **Administration → Users and access → Service accounts** and export its token as `TVT_GRAFANA_TOKEN`.

## Where the usage evidence lives (Phase 0 spikes)

| Evidence | Where to look |
| --- | --- |
| Prometheus query log | `lab-logs/prometheus/query.log` (before Nov 12, 2026: `/prometheus/query.log` on the data volume) |
| Loki query stats | `lab-logs/loki.log` or `podman compose logs loki` (lines containing `metrics.go`) |
| Grafana router log (dashboard loads) | `podman compose logs grafana \| grep 'path=/api/dashboards/uid/'` |
| Mimir query stats (with dashboard and panel headers) | `podman compose logs mimir \| grep 'msg="query stats"'` |
| Loki bytes per stream | `curl -G localhost:3100/loki/api/v1/index/volume --data-urlencode 'query={app="shop"}'` |
| Prometheus cardinality | `curl localhost:9090/api/v1/status/tsdb` |
| Mimir cardinality | `curl 'localhost:9009/prometheus/api/v1/cardinality/label_names'` |

## The seeded scenario

See [`ground-truth.yaml`](ground-truth.yaml). In short:

- **Hard keeps:** `shop_http_requests_total` (error-rate alert), histogram buckets that feed a latency alert through a recording rule, the alert-only `shop_payment_queue_depth`, the audit log stream (Loki alert), `shop_order_export_lag_seconds`, which only a **Grafana-managed** alert reads (`grafana/provisioning/alerting/`; the Prometheus rules API can't see it), `shop_inventory_sync_last_success_timestamp_seconds`, read only by a staleness-plus-`absent()` alert that returns nothing while the sync runs (`INVENTORY_SYNC=stale` or `missing` on the shop makes it fire), `shop_checkout_attempts_total`, read only by the Sloth SLO in `slos/`, and `shop_payment_gateway_retries_total`, read only by a query step in `runbooks/payment-queue-backlog.md`.
- **Dormant by name:** never-read metrics that tvt must ask the owner about, not drop: error, latency, saturation and queue-depth signals, plus the security-signal guard's two seeds, `shop_login_attempts_total` (an authorization outcome) and `shop_fulfillment_queue_age_seconds` (a queue's age).
- **Used:** the Shop Overview panels, plus one ad hoc node-memory query.
- **The /healthz scenario:** a simulated fleet of probers hits `/healthz` 30 times a second. Pass rate is tracked in metrics (panel 7), and every successful check is also logged into the same info stream as real traffic, where it makes up about 64% of the bytes. tvt should report that pattern with its cost and hand the line-level cut to [zeroreads](https://github.com/Bisman-Singh/zeroreads), not drop or reroute the stream. zeroreads can be pointed at the lab to prove the cut; panel 8 (log lines per second) is the value change it should respect. Loki's pattern ingester is on, so `curl -G localhost:3100/loki/api/v1/patterns --data-urlencode 'query={app="shop", component="api"}' --data-urlencode "start=$(date -v-1H +%s)"` shows the patterns.
- **Waste:** 960 `shop_cache_*` series, high-cardinality feature-flag counters, `_created` series, a recording rule nobody uses, most node-exporter metrics, the `user_id` label on cart operations, and the debug log stream (about 88% of log bytes).

## Claude Code traces

Claude Code can export OpenTelemetry traces (beta) to the lab: spans for each prompt, model request, tool call and hook, viewed in Grafana's Tempo datasource (Explore, search `service.name = claude-code`). Set this in the shell that runs `claude`:

```sh
export CLAUDE_CODE_ENABLE_TELEMETRY=1
export CLAUDE_CODE_ENHANCED_TELEMETRY_BETA=1   # traces are beta
export OTEL_TRACES_EXPORTER=otlp
export OTEL_METRICS_EXPORTER=none              # keep Claude Code's series and events out of the lab
export OTEL_LOGS_EXPORTER=none
export OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf
export OTEL_EXPORTER_OTLP_ENDPOINT=http://<lab-host>:4318
```

Metrics and logs are off on purpose: they would add `claude_code_*` series and a log stream that `ground-truth.yaml` knows nothing about. The receiver is unauthenticated OTLP on `0.0.0.0` (with Grafana on 3000, the only published ports that are not loopback): use it on a trusted network, or change the binding in `compose.yaml` to `127.0.0.1` and tunnel `ssh -L 4318:localhost:4318`. The synthetic agent's receiver (container port 4318) is not published, and its spans still go to nop.

Sixteen dashboards read these traces, from the CLI (`service.name` `claude-code`) and the desktop app (`claude-code-desktop`). They match on span name, compute everything in Grafana from trace searches, and query only Tempo. Expanding a span shows the account email and IDs.

- What happened: *Spend and usage*, *Request health*, *Tools and approvals*, *Session detail*, *Where the time goes* (Claude, tools or approval).
- Can I trust it: *Telemetry health* (what still sends, and whether the alerts' query works) and *Release watch* (cost, speed and tool success by Claude Code version).
- Where to save: *Cache restarts* (requests that write the whole context to cache again), *Starting weight* (context and cost before any work), *Right-size* (Fable spend at Opus 5.6 rates), *Tool output weight* (what tool results add to the context), *Spend pace* (spend per active hour), *Busywork* (plan updates, sleeps, failures, background requests), *Long-running prompts* (10 or more requests), *Short sessions* (three or fewer requests after loading a context) and *Thinking share* (reasoning tokens in the output).

A 7-day search takes Tempo several seconds here, so open one or two of these at a time: several at once can starve Tempo of time to take in new spans.

Two things to keep when editing their queries. `| by(span:id)` comes before `select`: without it, Tempo's search drops spans of a trace stored in several blocks and returns at most 100 per trace, so totals come out low. It is slow, so panels that need the same spans reuse one query through the `-- Dashboard --` datasource.

tvt reads a query on a datasource it doesn't parse as PromQL. A bare `$variable`, or a Tempo label-values variable, then looks like a reader of every metric. The dashboards' variables (`query.query`) and trace panel (`expr`) therefore carry a placeholder text that Grafana ignores, and so do the alert queries (`expr`) below: keep it when editing them.

Two Grafana-managed alerts read them too (`grafana/provisioning/alerting/claude-code-alerts.yml`) and send to [ntfy](https://ntfy.sh): *Claude Code spend pace* (over 10 USD in an hour) and *Claude Code heavy start* (a request with nothing in cache and over 200K tokens: a new session, or a reload of an old one). They use TraceQL metrics, which is why `tempo/tempo.yaml` runs the metrics generator with only `local-blocks`: it writes nothing to Prometheus. Compare costs with `0.0`, not `0`: in a metrics query the integer matches no decimal value.

The ntfy address is a secret: whoever knows it can read and send the alerts. Put it, ending in `?template=grafana`, in a file outside the repo with `chmod 600`, and set that file's full path as `CLAUDE_NTFY_URL_FILE` in `.env`. Then run `make up`. Without it the alerts go nowhere. The shop's own alerts never go to ntfy.

## Dynatrace seed

[`dynatrace/`](dynatrace/) is separate from the Podman stack. `dynatrace/seed.sh` seeds a Dynatrace SaaS test tenant with read and unread metrics and logs, and `dynatrace/ground-truth.yaml` lists what tvt should conclude about them. It writes to the tenant, so it needs its own write token. See [`dynatrace/README.md`](dynatrace/README.md).

## Versions

Images are pinned in `compose.yaml` and `Makefile`. Bump them together.

## Vendor parity rule

The opsmastery tools in active development share one list of supported observability vendors. When an adapter in one of them gets a new vendor, the others with vendor adapters are updated in the same pass: code, specs, docs, tests, vendor lists, and README or support matrices. Tools that are not in active development are not part of the pass.

- tvt-lab has no vendor adapters. It runs the self-hosted backends tvt reads, one folder per backend. When tvt gains a backend that can be self-hosted, add it here with seeded waste and seeded readers. SaaS-only vendors are exempt: tvt tests them against recorded fixtures.
- If a vendor does not apply to a tool in the pass, its docs say so, with the reason. "Not yet" is not a reason.
- A PR that adds a vendor links the matching PRs in the other repos in the pass.
