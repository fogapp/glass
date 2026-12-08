// Generates OTLP metrics fixtures with the official protos (go.opentelemetry.io/proto/otlp).
package main

import (
	"os"
	"path/filepath"

	colmetrics "go.opentelemetry.io/proto/otlp/collector/metrics/v1"
	common "go.opentelemetry.io/proto/otlp/common/v1"
	metrics "go.opentelemetry.io/proto/otlp/metrics/v1"
	resource "go.opentelemetry.io/proto/otlp/resource/v1"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"
)

const t0 = uint64(1_790_000_000) * 1_000_000_000
const sec = uint64(1_000_000_000)

func str(k, v string) *common.KeyValue {
	return &common.KeyValue{Key: k, Value: &common.AnyValue{Value: &common.AnyValue_StringValue{StringValue: v}}}
}
func i64(k string, v int64) *common.KeyValue {
	return &common.KeyValue{Key: k, Value: &common.AnyValue{Value: &common.AnyValue_IntValue{IntValue: v}}}
}
func f(v float64) *float64 { return &v }

func res() *resource.Resource {
	return &resource.Resource{Attributes: []*common.KeyValue{
		str("service.name", "checkout"), str("service.version", "1.2.3"), str("host.name", "box1"),
		i64("process.pid", 4242), str("service.instance.id", "6f1c0b8e-0000-4000-8000-000000000001"),
		str("telemetry.sdk.name", "opentelemetry"), str("telemetry.sdk.language", "go"), str("telemetry.sdk.version", "1.30.0"),
	}}
}

func cumHist(at uint64, counts []uint64, count uint64, sum float64) *metrics.Metric {
	return &metrics.Metric{Name: "rpc.duration", Unit: "ms", Data: &metrics.Metric_Histogram{Histogram: &metrics.Histogram{
		AggregationTemporality: metrics.AggregationTemporality_AGGREGATION_TEMPORALITY_CUMULATIVE,
		DataPoints: []*metrics.HistogramDataPoint{{StartTimeUnixNano: t0 - 600*sec, TimeUnixNano: at,
			Count: count, Sum: f(sum), BucketCounts: counts, ExplicitBounds: []float64{10, 100, 1000}, Min: f(1), Max: f(5000)}},
	}}}
}

func cumSum(at uint64, v int64) *metrics.Metric {
	return &metrics.Metric{Name: "http.server.requests", Unit: "{request}", Data: &metrics.Metric_Sum{Sum: &metrics.Sum{
		AggregationTemporality: metrics.AggregationTemporality_AGGREGATION_TEMPORALITY_CUMULATIVE, IsMonotonic: true,
		DataPoints: []*metrics.NumberDataPoint{{Attributes: []*common.KeyValue{str("http.route", "/a")},
			StartTimeUnixNano: t0 - 600*sec, TimeUnixNano: at, Value: &metrics.NumberDataPoint_AsInt{AsInt: v}}},
	}}}
}

func first() *colmetrics.ExportMetricsServiceRequest {
	at := t0 + sec
	ms := []*metrics.Metric{
		{Name: "system.memory.usage", Unit: "By", Data: &metrics.Metric_Gauge{Gauge: &metrics.Gauge{DataPoints: []*metrics.NumberDataPoint{
			{Attributes: []*common.KeyValue{str("state", "used")}, TimeUnixNano: at, Value: &metrics.NumberDataPoint_AsInt{AsInt: 1000}},
			{Attributes: []*common.KeyValue{str("state", "free")}, TimeUnixNano: at, Value: &metrics.NumberDataPoint_AsDouble{AsDouble: 500.5}},
			{Attributes: []*common.KeyValue{str("state", "gone")}, TimeUnixNano: at, Flags: 1},
		}}}},
		cumSum(at, 100),
		{Name: "queue.depth", Unit: "1", Data: &metrics.Metric_Sum{Sum: &metrics.Sum{
			AggregationTemporality: metrics.AggregationTemporality_AGGREGATION_TEMPORALITY_CUMULATIVE, IsMonotonic: false,
			DataPoints: []*metrics.NumberDataPoint{{StartTimeUnixNano: t0 - 600*sec, TimeUnixNano: at, Value: &metrics.NumberDataPoint_AsInt{AsInt: 7}}},
		}}},
		{Name: "jobs.done", Data: &metrics.Metric_Sum{Sum: &metrics.Sum{
			AggregationTemporality: metrics.AggregationTemporality_AGGREGATION_TEMPORALITY_DELTA, IsMonotonic: true,
			DataPoints: []*metrics.NumberDataPoint{{TimeUnixNano: at, Value: &metrics.NumberDataPoint_AsInt{AsInt: 3}}},
		}}},
		{Name: "http.server.duration", Unit: "ms", Data: &metrics.Metric_Histogram{Histogram: &metrics.Histogram{
			AggregationTemporality: metrics.AggregationTemporality_AGGREGATION_TEMPORALITY_DELTA,
			DataPoints: []*metrics.HistogramDataPoint{{TimeUnixNano: at, Count: 4, Sum: f(250), BucketCounts: []uint64{1, 2, 1, 0},
				ExplicitBounds: []float64{10, 100, 1000}, Min: f(5), Max: f(300)}},
		}}},
		{Name: "db.duration", Unit: "ms", Data: &metrics.Metric_ExponentialHistogram{ExponentialHistogram: &metrics.ExponentialHistogram{
			AggregationTemporality: metrics.AggregationTemporality_AGGREGATION_TEMPORALITY_DELTA,
			DataPoints: []*metrics.ExponentialHistogramDataPoint{{TimeUnixNano: at, Count: 4, Sum: f(30), Scale: 2, ZeroCount: 1,
				Positive: &metrics.ExponentialHistogramDataPoint_Buckets{Offset: 3, BucketCounts: []uint64{1, 0, 2}}}},
		}}},
		{Name: "gc.pause", Unit: "ms", Data: &metrics.Metric_Summary{Summary: &metrics.Summary{DataPoints: []*metrics.SummaryDataPoint{
			{TimeUnixNano: at, Count: 10, Sum: 20, QuantileValues: []*metrics.SummaryDataPoint_ValueAtQuantile{{Quantile: 0.5, Value: 1.5}, {Quantile: 0.99, Value: 9}}},
		}}}},
		{Name: "broken.gauge", Data: &metrics.Metric_Gauge{Gauge: &metrics.Gauge{DataPoints: []*metrics.NumberDataPoint{{TimeUnixNano: at}}}}},
		cumHist(at, []uint64{1, 1, 0, 0}, 2, 60),
	}
	return wrap(ms)
}

func second() *colmetrics.ExportMetricsServiceRequest {
	at := t0 + 11*sec
	return wrap([]*metrics.Metric{cumSum(at, 130), cumHist(at, []uint64{2, 3, 0, 1}, 6, 2060)})
}

func wrap(ms []*metrics.Metric) *colmetrics.ExportMetricsServiceRequest {
	return &colmetrics.ExportMetricsServiceRequest{ResourceMetrics: []*metrics.ResourceMetrics{{
		Resource: res(), ScopeMetrics: []*metrics.ScopeMetrics{{Scope: &common.InstrumentationScope{Name: "fixture", Version: "1"}, Metrics: ms}},
	}}}
}

func main() {
	dir := os.Args[1]
	for name, req := range map[string]*colmetrics.ExportMetricsServiceRequest{"first": first(), "second": second()} {
		b, err := proto.Marshal(req)
		if err != nil {
			panic(err)
		}
		os.WriteFile(filepath.Join(dir, name+".pb"), b, 0o644)
		j, err := protojson.MarshalOptions{UseEnumNumbers: true, Multiline: true, Indent: "  "}.Marshal(req)
		if err != nil {
			panic(err)
		}
		os.WriteFile(filepath.Join(dir, name+".json"), append(j, '\n'), 0o644)
	}
}
