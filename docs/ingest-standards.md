# Metrics from standard senders: InfluxDB line protocol and OTLP

Glass's own agents speak [`glass-ingest/1`](ingest-protocol.md). Most
software that exports metrics doesn't, so Glass also accepts the two
formats that cover nearly all of it:

- **InfluxDB line protocol** over HTTP: Proxmox VE, Telegraf, Home
  Assistant, Glances, and most NAS and router firmware that offers
  "export to InfluxDB".
- **OTLP/HTTP metrics**: any OpenTelemetry SDK or Collector, which is where
  newer software is going.

Both use the same ingest keys as the agents. A key belongs to one app, and
everything sent with it lands in that app. Make an app per sender (for
example `proxmox`) under **Settings › Apps**, and mint a key for it.

What arrives is folded into the same ten-second metric records an agent
sends, then stored, rolled up, queried and charted like every other
metric. Each sender shows up as a process on the Fleet page, and if it
goes quiet Triage notices.

Only metrics are accepted. Traces and logs still come from the agents.

## InfluxDB line protocol

| | |
|---|---|
| v2 write | `POST {GLASS}/ingest/influx/api/v2/write` |
| v1 write | `POST {GLASS}/ingest/influx/write` |
| Ping | `GET` or `HEAD {GLASS}/ingest/influx/ping`, answers 204 |
| Key | `Authorization: Token <key>` (v2), `Bearer <key>`, or basic auth with the key as the password (v1) |
| Body | line protocol, gzipped or not, whatever the Content-Type says |
| Answer | 204 when written; `{"code", "message"}` with 400, 401, 413 or 429 when not |

The `org`, `bucket` and `db` parameters are accepted and ignored. The key
alone says where the metrics go. The key is never taken from the query
string, because a URL lands in every access log on the way.

`precision` is read as InfluxDB reads it (`ns`, `us`, `ms`, `s`, and v1's
`n`, `u`, `m`, `h`). When a sender doesn't name one, the timestamp's size
says its unit instead of assuming nanoseconds, so a sender that writes
seconds without saying so still lands at the right time. A line with no
timestamp is stamped on arrival.

What each line becomes:

- Every numeric field becomes a **gauge** named `measurement.field`. A
  field called `value` is named just `measurement`. Line protocol doesn't
  say whether a number is a level or a running total, so it is kept as the
  level it was sent as. A running total such as bytes sent can be charted
  as a rate in Explore.
- Integers (`8i`, `8u`) and floats are numbers. Booleans are 1 and 0.
  Strings are not metrics and are left out.
- The line's tags are the series' tags (up to 20).
- Characters a metric name can't hold become `_`, and a name that doesn't
  start with a letter gets an `m_` prefix.
- A line that can't be read is skipped and the rest are kept. If no line
  in the body can be read, the answer is 400.

### Proxmox VE

**Datacenter › Metric Server › Add › InfluxDB**:

| Field | Value |
|---|---|
| Server | Glass's host name, e.g. `glass.home.example` |
| Port | `443` |
| Protocol | `HTTPS` |
| Organization, Bucket | anything, e.g. `home` and `proxmox` |
| Token | the ingest key |
| API Path Prefix (advanced) | `/ingest/influx` |

Proxmox then sends its node, guest and storage figures: `cpustat.*`,
`memory.*`, `blockstat.*`, `nics.*`, `system.*` and so on, tagged with
`host`, `object`, `vmid` and `nodename`. These are the host's view of
each guest, which a guest can't see from inside.

### Telegraf

```toml
[[outputs.influxdb_v2]]
  urls = ["https://glass.home.example/ingest/influx"]
  token = "glass_ing_…"
  organization = "home"
  bucket = "telegraf"
```

Or, with the v1 output: `urls = ["https://glass.home.example/ingest/influx"]`,
`password = "glass_ing_…"` and `skip_database_creation = true`.

## OTLP/HTTP metrics

| | |
|---|---|
| Endpoint | `POST {GLASS}/ingest/otlp/v1/metrics` |
| Key | `Authorization: Bearer <key>` |
| Body | `application/x-protobuf` (the default) or `application/json`, gzipped or not |
| Answer | 200 with an `ExportMetricsServiceResponse`, carrying `partial_success` when some data points could not be read. When refused, a `google.rpc.Status` with 400, 401, 413, 415 or 429 (429 with `Retry-After`), in the request's own encoding |

For an SDK, the standard environment variables are enough:

```
OTEL_EXPORTER_OTLP_METRICS_ENDPOINT=https://glass.home.example/ingest/otlp/v1/metrics
OTEL_EXPORTER_OTLP_METRICS_HEADERS=Authorization=Bearer%20glass_ing_…
```

`OTEL_EXPORTER_OTLP_ENDPOINT=https://glass.home.example/ingest/otlp` works
too, but it also points traces and logs there, which Glass refuses. For a
Collector, use an `otlphttp` exporter with
`metrics_endpoint: https://glass.home.example/ingest/otlp/v1/metrics` and
the header.

### What each metric becomes

| OTLP | Glass |
|---|---|
| Gauge | gauge |
| Sum, monotonic, delta | counter: each value is an increment |
| Sum, monotonic, cumulative | counter: each total minus the one before |
| Sum, not monotonic, cumulative | gauge: the total is the level (an up-down counter) |
| Sum, not monotonic, delta | counter: increments, which may be negative |
| Histogram (explicit bounds) | distribution: each bucket's count placed in Glass's sketch at a value inside the bucket |
| Exponential histogram | distribution: the same, from each bucket's midpoint |
| Summary | one gauge for each quantile, tagged `quantile` |

- **Percentiles** from a histogram are as precise as the sender's buckets.
  Glass's own sketch is about 1% precise, but a bucket of (100, 1000] can
  only say a value was somewhere in it. Zero and negative values count as
  zero.
- **Cumulative totals** are turned into increments by remembering the last
  total of each series, in memory. The first total Glass sees from a series
  is only remembered, because there's nothing to subtract it from. The
  exception is a series that started within the last minute: all of its
  total is new, so all of it counts. A total that goes backwards, or a new
  start time, is a restart, and all of the new total counts. After Glass
  restarts, one export from each series is used up this way. A cumulative
  histogram's min and max cover the series' whole life, so they are not
  kept.
- **The resource is the process.** `service.name` is its kind,
  `host.name` its host (or the sender's address), `process.pid` its pid
  and `service.version` its release, so a new version shows as a deploy
  marker.
- **Tags** are the data point's attributes plus `service.name`,
  `host.name`, `container.name` and `deployment.environment(.name)` from
  the resource, up to 20. The rest of the resource (instance ids, pids,
  SDK versions) would make a new series every time the process restarts,
  so it isn't used for tags.
- A data point flagged as having no recorded value is ignored. A point with
  no value, or a metric whose name has nothing Glass can use, is counted in
  `partial_success.rejected_data_points`.

## Limits

These are the same as for the agents:

- 4 MiB on the wire and 32 MiB inflated per request.
- The ingest key's rate limit, counted in metric records after folding.
- 20,000 records per request after folding (one series in one ten-second
  window is one record). Above that the answer is 413: send smaller
  batches.
- At most 2,000 tag sets per metric name per app. Beyond that, new tag
  sets fold into one `glass_overflow:true` series.
