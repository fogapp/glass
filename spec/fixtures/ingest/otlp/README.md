# OTLP metrics fixtures

`first` and `second` are one ExportMetricsServiceRequest each, as binary
protobuf (`.pb`) and as OTLP/JSON (`.json`, enums as numbers), written by
the official protos (`go.opentelemetry.io/proto/otlp`) so Glass's own
decoder is tested against bytes it did not make. Times are around
1790000000 (2026-09-21); `second` is the same process ten seconds later,
so its cumulative totals can be told apart from `first`'s.

`first` holds one of every metric type: a gauge (with a point flagged as
having no recorded value), a cumulative monotonic sum, a cumulative
up-down sum, a delta sum, an explicit-bounds and an exponential histogram
(delta), a summary, a gauge point with no value (rejected), and a
cumulative histogram. `second` advances the two cumulative series.

To regenerate: `cd generate && go run . ..` — it builds both requests
with the official protos and writes `proto.Marshal` and
`protojson.MarshalOptions{UseEnumNumbers: true}` of each. The specs assert
these values, so change the generator and the specs together.
