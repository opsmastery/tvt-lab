#!/usr/bin/env bash
# Seed a Dynatrace SaaS trial tenant with known-used and known-unused telemetry,
# so a tvt scan of it can be compared with dynatrace/ground-truth.yaml.
#
# This script WRITES to the tenant. It uses its own tokens (DT_SEED_*), never the
# read-only tokens tvt scans with. Run it only against a trial or test tenant.
#
#   dynatrace/seed.sh check            show what is set and what would run; sends nothing
#   dynatrace/seed.sh ingest [N]       send metrics and logs N times, 60 s apart (default 1)
#   dynatrace/seed.sh readers          create the anomaly detector, SLO, dashboards and notebooks
#   dynatrace/seed.sh queries          run ad hoc metric queries, to fill the query log
#   dynatrace/seed.sh all [N]          readers, then ingest N times, then queries
#
# Environment:
#   DT_ENVIRONMENT            environment id, the abc12345 in abc12345.apps.dynatrace.com
#   DT_SEED_PLATFORM_TOKEN    platform token (dt0s16...), required. Scopes:
#                             openpipeline:metrics:ingest, openpipeline:logs:ingest,
#                             storage:metrics:read, storage:logs:read, storage:buckets:read,
#                             settings:objects:read, settings:objects:write,
#                             settings:schemas:read, slo:slos:read, slo:slos:write,
#                             document:documents:read, document:documents:write
#   DT_SEED_API_TOKEN         optional classic token (ReadConfig, WriteConfig) for the
#                             classic dashboard. The config API refuses platform tokens,
#                             and some accounts cannot create classic tokens. Without it
#                             the classic dashboard is skipped and reported.
#
# Ingest and settings go through the classic API passthrough on the apps host
# (/platform/classic/environment-api/v2), which accepts a platform token. Checked on
# a trial tenant, Dec 19, 2026. Each call prints its HTTP status and the response
# body on failure. A failed call fails the run.
set -euo pipefail

CMD="${1:-check}"; ROUNDS="${2:-1}"
: "${DT_ENVIRONMENT:?set DT_ENVIRONMENT to the environment id}"
case "$DT_ENVIRONMENT" in
  *[!a-z0-9]*) echo "DT_ENVIRONMENT must be the bare id (letters and digits), not a URL" >&2; exit 2 ;;
esac
LIVE="https://${DT_ENVIRONMENT}.live.dynatrace.com"
APPS="https://${DT_ENVIRONMENT}.apps.dynatrace.com"
CLASSIC="${APPS}/platform/classic/environment-api/v2"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
FAILED=0

command -v curl >/dev/null || { echo "missing curl" >&2; exit 1; }
command -v jq   >/dev/null || { echo "missing jq (brew install jq)" >&2; exit 1; }

have_classic()  { [ -n "${DT_SEED_API_TOKEN:-}" ]; }
have_platform() { [ -n "${DT_SEED_PLATFORM_TOKEN:-}" ]; }

# call <label> <classic|platform> <method> <url> [curl args...]
# Prints "label: status". Body goes to $TMP/body. Never prints a token.
call() {
  local label="$1" kind="$2" method="$3" url="$4"; shift 4
  local auth status
  if [ "$kind" = classic ]; then auth="Authorization: Api-Token ${DT_SEED_API_TOKEN}"
  else auth="Authorization: Bearer ${DT_SEED_PLATFORM_TOKEN}"; fi
  status="$(curl -sS --max-redirs 0 -o "$TMP/body" -w '%{http_code}' -X "$method" \
    -H "$auth" -H 'User-Agent: tvt-lab-seed' "$@" "$url" || echo 000)"
  case "$status" in
    2*) printf '  ok    %s (%s)\n' "$label" "$status"; return 0 ;;
    *)  printf '  FAIL  %s (%s)\n' "$label" "$status"; head -c 600 "$TMP/body" 2>/dev/null | sed 's/^/        /'; echo
        FAILED=$((FAILED+1)); return 1 ;;
  esac
}

# ---------------------------------------------------------------- ingest ----
metric_lines() {
  local r=$((RANDOM % 40))
  for region in us-east us-west eu-central; do
    echo "tvt.seed.checkout.requests,region=${region},tier=web $((200 + r))"
    echo "tvt.seed.checkout.errors,region=${region},tier=web $((2 + r % 5))"
    echo "tvt.seed.notebook_only.latency_ms,region=${region} $((80 + r))"
    echo "tvt.seed.classic_only.queue_depth,region=${region} $((10 + r % 7))"
    echo "tvt.seed.queried_only.cache_hits,region=${region} $((900 + r))"
    echo "tvt.seed.unused.legacy_gauge,region=${region} $((5 + r % 3))"
  done
  # Unused and high cardinality: 200 series nobody reads.
  for i in $(seq 1 200); do
    echo "tvt.seed.unused.debug_counter,session=s${i},region=us-east 1"
  done
  # Used metric with one dimension nobody groups or filters by.
  for b in $(seq 1 20); do
    echo "tvt.seed.checkout.cart_value,region=us-east,build=b${b} $((30 + b))"
  done
}

log_lines() {
  local now; now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  {
    for i in $(seq 1 150); do
      jq -cn --arg t "$now" --arg i "$i" '{timestamp:$t, "log.source":"tvt-seed-debug", "service.name":"tvt-seed-shop", loglevel:"DEBUG", content:("cache probe ok shard=" + $i)}'
    done
    for i in $(seq 1 10); do
      jq -cn --arg t "$now" --arg i "$i" '{timestamp:$t, "log.source":"tvt-seed-audit", "service.name":"tvt-seed-shop", loglevel:"INFO", content:("login outcome=success user=u" + $i)}'
    done
  } | jq -cs .
}

do_ingest() {
  have_platform || { echo "  skip  ingest: DT_SEED_PLATFORM_TOKEN is not set"; FAILED=$((FAILED+1)); return; }
  local n
  for n in $(seq 1 "$ROUNDS"); do
    echo "ingest round ${n}/${ROUNDS}"
    metric_lines > "$TMP/metrics.txt"
    call "metrics ($(wc -l < "$TMP/metrics.txt" | tr -d ' ') lines)" platform POST "$CLASSIC/metrics/ingest" \
      -H 'Content-Type: text/plain; charset=utf-8' --data-binary "@$TMP/metrics.txt" || true
    log_lines > "$TMP/logs.json"
    call "logs ($(jq length "$TMP/logs.json") records)" platform POST "$CLASSIC/logs/ingest" \
      -H 'Content-Type: application/json; charset=utf-8' --data-binary "@$TMP/logs.json" || true
    [ "$n" -lt "$ROUNDS" ] && sleep 60
  done
  return 0
}

# --------------------------------------------------------------- readers ----
# The classic metric events schema (builtin:anomaly-detection.metric-events) does not
# exist on a tenant without classic apps. The reader is a Davis anomaly detector.
DETECTORS="builtin:davis.anomaly-detectors"
exists_setting() { # title
  call "list anomaly detectors" platform GET "$CLASSIC/settings/objects?schemaIds=${DETECTORS}&fields=objectId,value&pageSize=500" >/dev/null || return 1
  jq -e --arg s "$1" '.items[]? | select(.value.title == $s)' "$TMP/body" >/dev/null
}

seed_metric_event() {
  local title="tvt seed: checkout errors high"
  if exists_setting "$title"; then echo "  have  anomaly detector"; return; fi
  jq -n --arg s "$title" --arg schema "$DETECTORS" '[{
    schemaId: $schema, scope: "environment",
    value: {
      enabled: true, title: $s, description: "Seeded by tvt-lab. Safe to delete.", source: "tvt-lab seed",
      executionSettings: {},
      analyzer: {
        name: "dt.statistics.ui.anomaly_detection.StaticThresholdAnomalyDetectionAnalyzer",
        input: [
          {key: "query", value: "timeseries sum(tvt.seed.checkout.errors), by: {region}"},
          {key: "threshold", value: "1000"},
          {key: "alertCondition", value: "ABOVE"},
          {key: "alertOnMissingData", value: "false"},
          {key: "violatingSamples", value: "3"},
          {key: "slidingWindow", value: "5"},
          {key: "dealertingSamples", value: "5"}]},
      eventTemplate: {properties: [
        {key: "event.type", value: "CUSTOM_ALERT"},
        {key: "event.name", value: $s},
        {key: "event.description", value: "Seeded by tvt-lab. Safe to delete."}]}
    }}]' > "$TMP/me.json"
  call "create anomaly detector" platform POST "$CLASSIC/settings/objects" \
    -H 'Content-Type: application/json' --data-binary "@$TMP/me.json" || true
}

seed_slo() {
  local name="tvt seed checkout success"
  if call "list SLOs" platform GET "$APPS/platform/slo/v1/slos?page-size=200" >/dev/null \
     && jq -e --arg n "$name" '.slos[]? | select(.name == $n)' "$TMP/body" >/dev/null; then
    echo "  have  SLO"; return
  fi
  jq -n --arg n "$name" '{
    name: $n, description: "Seeded by tvt-lab. Safe to delete.", tags: [],
    criteria: [{timeframeFrom: "now-7d", timeframeTo: "now", target: 99, warning: 99.5}],
    customSli: {indicator: "timeseries {total = sum(tvt.seed.checkout.requests), errors = sum(tvt.seed.checkout.errors)} | fieldsAdd sli = ((total[] - errors[]) / total[]) * 100 | fieldsRemove total, errors"}
  }' > "$TMP/slo.json"
  call "create SLO" platform POST "$APPS/platform/slo/v1/slos" \
    -H 'Content-Type: application/json' --data-binary "@$TMP/slo.json" || true
}

seed_classic_dashboard() {
  local name="tvt seed classic"
  have_classic || { echo "  skip  classic dashboard: DT_SEED_API_TOKEN is not set (tvt.seed.classic_only.queue_depth gets no reader)"; return; }
  if call "list classic dashboards" classic GET "$LIVE/api/config/v1/dashboards" >/dev/null \
     && jq -e --arg n "$name" '.dashboards[]? | select(.name == $n)' "$TMP/body" >/dev/null; then
    echo "  have  classic dashboard"; return
  fi
  jq -n --arg n "$name" '
    def tile($title; $sel; $left): {
      name: $title, tileType: "DATA_EXPLORER", configured: true, customName: $title,
      bounds: {top: 0, left: $left, width: 456, height: 304}, tileFilter: {},
      queries: [{id: "A", metricSelector: $sel, spaceAggregation: "AUTO", timeAggregation: "DEFAULT", enabled: true}],
      visualConfig: {type: "GRAPH_CHART", global: {}, rules: [], axes: {xAxis: {visible: true}, yAxes: []}}
    };
    {dashboardMetadata: {name: $n, shared: true, owner: "tvt-seed"},
     tiles: [tile("Queue depth"; "tvt.seed.classic_only.queue_depth:splitBy(region):avg"; 0),
             tile("Checkout requests"; "tvt.seed.checkout.requests:splitBy(region):sum"; 456)]}' > "$TMP/cd.json"
  call "create classic dashboard" classic POST "$LIVE/api/config/v1/dashboards" \
    -H 'Content-Type: application/json' --data-binary "@$TMP/cd.json" || true
}

seed_document() { # type name content-file
  local type="$1" name="$2" file="$3"
  if call "list ${type}s" platform GET "$APPS/platform/document/v1/documents?page-size=500" >/dev/null \
     && jq -e --arg n "$name" --arg t "$type" '.documents[]? | select(.name == $n and .type == $t)' "$TMP/body" >/dev/null; then
    echo "  have  $type \"$name\""; return
  fi
  call "create $type \"$name\"" platform POST "$APPS/platform/document/v1/documents" \
    --form-string "name=$name" --form-string "type=$type" -F "content=@${file};type=application/json" || true
}

seed_documents() {
  jq -n '{version: 13, variables: [],
    tiles: {"0": {type: "data", title: "Checkout requests", visualization: "lineChart",
                  query: "timeseries sum(tvt.seed.checkout.requests), by: {region}"},
            "1": {type: "data", title: "Cart value", visualization: "lineChart",
                  query: "timeseries avg(tvt.seed.checkout.cart_value), by: {region}"}},
    layouts: {"0": {x: 0, y: 0, w: 12, h: 6}, "1": {x: 12, y: 0, w: 12, h: 6}}}' > "$TMP/dash.json"
  seed_document dashboard "tvt seed dashboard" "$TMP/dash.json"
  jq -n '{version: "5", defaultTimeframe: {from: "now-2h", to: "now"},
    sections: [{id: "s1", type: "dql", title: "Latency",
                state: {input: {value: "timeseries avg(tvt.seed.notebook_only.latency_ms), by: {region}"}}}]}' > "$TMP/nb.json"
  seed_document notebook "tvt seed notebook" "$TMP/nb.json"
}

do_readers() {
  have_platform || { echo "  skip  readers: DT_SEED_PLATFORM_TOKEN is not set"; FAILED=$((FAILED+1)); return; }
  echo "readers"
  seed_metric_event; seed_slo; seed_classic_dashboard; seed_documents
}

# --------------------------------------------------------------- queries ----
# Metric queries only: Dynatrace does not bill them. No log, span or event query.
do_queries() {
  have_platform || { echo "  skip  ad hoc queries: DT_SEED_PLATFORM_TOKEN is not set"; FAILED=$((FAILED+1)); return; }
  echo "ad hoc queries"
  local q
  for q in \
    'timeseries sum(tvt.seed.queried_only.cache_hits), by: {region}' \
    'timeseries sum(tvt.seed.checkout.requests), by: {region}' \
    'timeseries avg(tvt.seed.checkout.cart_value), by: {region}'; do
    jq -n --arg q "$q" '{query: $q, maxResultRecords: 100, requestTimeoutMilliseconds: 20000}' > "$TMP/q.json"
    call "query: ${q%%,*}" platform POST "$APPS/platform/storage/query/v1/query:execute" \
      -H 'Content-Type: application/json' --data-binary "@$TMP/q.json" || true
  done
}

do_check() {
  echo "environment: ${DT_ENVIRONMENT}"
  echo "classic host: ${LIVE}"
  echo "platform host: ${APPS}"
  have_platform && echo "DT_SEED_PLATFORM_TOKEN: set" || echo "DT_SEED_PLATFORM_TOKEN: NOT set (nothing can run)"
  have_classic  && echo "DT_SEED_API_TOKEN: set"      || echo "DT_SEED_API_TOKEN: not set (the classic dashboard is skipped)"
  echo "metric lines per round: $(metric_lines | wc -l | tr -d ' ')"
  echo "log records per round: $(log_lines | jq length)"
  echo "nothing was sent"
}

case "$CMD" in
  check)   do_check ;;
  ingest)  do_ingest ;;
  readers) do_readers ;;
  queries) do_queries ;;
  all)     do_readers; do_ingest; do_queries ;;
  *) echo "usage: $0 check | ingest [N] | readers | queries | all [N]" >&2; exit 2 ;;
esac

if [ "$FAILED" -gt 0 ]; then echo; echo "$FAILED step(s) failed or could not run"; exit 1; fi
[ "$CMD" = check ] || { echo; echo "done. Expected findings: dynatrace/ground-truth.yaml"; }
