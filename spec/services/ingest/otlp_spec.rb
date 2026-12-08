# typed: false
# frozen_string_literal: true

require "rails_helper"

# The fixtures are made by the official protos (go.opentelemetry.io/proto/otlp):
# spec/fixtures/ingest/otlp/README.md.
RSpec.describe "OTLP metrics" do
  let(:fixtures) { Rails.root.join("spec/fixtures/ingest/otlp") }
  let(:t0) { 1_790_000_000 }

  def protobuf(name) = Ingest::Otlp::Wire.decode(fixtures.join("#{name}.pb").binread)
  def json(name) = JSON.parse(fixtures.join("#{name}.json").read)

  def read(doc, at: t0 + 5) = Ingest::Otlp::Metrics.read(doc, app_id: 1, remote: "10.0.0.9", now: Time.at(at).utc)

  def records(result) = result.senders.flat_map { |sender| sender.window.records }

  def by_name(result, name) = records(result).select { |record| record["name"] == name }

  describe Ingest::Otlp::Wire do
    it "decodes protobuf into what the same request is as OTLP/JSON" do
      numbers = lambda do |value|
        case value
        when Hash then value.except("scope").transform_values { |item| numbers.call(item) }
        when Array then value.map { |item| numbers.call(item) }
        when /\A-?\d+\z/ then value.to_i
        when Float then value == value.to_i ? value.to_i : value
        else value
        end
      end
      %w[first second].each { |name| expect(numbers.call(protobuf(name))).to eq(numbers.call(json(name))) }
    end

    it "refuses a body that runs past its end" do
      bytes = fixtures.join("first.pb").binread
      expect { described_class.decode(bytes[0, bytes.bytesize - 3]) }.to raise_error(described_class::Malformed)
    end

    it "encodes the replies it sends" do
      expect(described_class.encode([ [ 1, 300 ], [ 2, "hi" ] ])).to eq("\x08\xAC\x02\x12\x02hi".b)
    end
  end

  describe Ingest::Otlp::Metrics do
    %w[protobuf json].each do |encoding|
      context "from #{encoding}" do
        let(:result) { read(encoding == "protobuf" ? protobuf("first") : json("first")) }

        it "makes the resource the process" do
          expect(result.senders.map(&:header)).to contain_exactly(have_attributes(
            kind: "checkout", host: "box1", pid: 4242, release: "1.2.3",
            runtime: { "client" => "opentelemetry", "agent" => "1.30.0", "language" => "go" }
          ))
        end

        it "keeps gauges as levels, tagged by the point and the resource's identifying few" do
          used = by_name(result, "system.memory.usage").find { |record| record["tags"]["state"] == "used" }
          expect(used).to include("kind" => "gauge", "unit" => "By", "ts" => t0, "last" => 1000.0,
            "tags" => { "state" => "used", "service.name" => "checkout", "host.name" => "box1" })
          # A point flagged as having no recorded value is no point at all.
          expect(by_name(result, "system.memory.usage").size).to eq(2)
        end

        it "makes monotonic deltas counters and up-down totals levels" do
          expect(by_name(result, "jobs.done").sole).to include("kind" => "counter", "sum" => 3.0)
          expect(by_name(result, "queue.depth").sole).to include("kind" => "gauge", "last" => 7.0)
          expect(by_name(result, "queue.depth").sole).not_to have_key("unit")
        end

        it "places histogram buckets in Glass's sketch" do
          explicit = by_name(result, "http.server.duration").sole
          expect(explicit).to include("kind" => "dist", "n" => 4, "sum" => 250.0, "min" => 5.0, "max" => 300.0)
          sketch = Telemetry::Sketch.from_pairs(explicit["sk"])
          expect(sketch.count).to eq(4)
          expect(sketch.quantile(0.5)).to be_within(1.5).of(55.0)

          exponential = by_name(result, "db.duration").sole
          # Four observations, one of them zero: three buckets' worth in the sketch.
          expect(exponential).to include("n" => 4, "sum" => 30.0)
          expect(Telemetry::Sketch.from_pairs(exponential["sk"]).count).to eq(3)
        end

        it "keeps a summary's quantiles as levels tagged with the quantile" do
          expect(by_name(result, "gc.pause").to_h { |record| [ record["tags"]["quantile"], record["last"] ] })
            .to eq("0.5" => 1.5, "0.99" => 9.0)
        end

        it "counts a point with no value as rejected" do
          expect(result.rejected).to eq(1)
          expect(by_name(result, "broken.gauge")).to be_empty
        end
      end
    end

    it "answers a cumulative total with what it added since the last one" do
      first = read(protobuf("first"))
      # Started ten minutes before Glass first saw it: nothing to subtract from yet.
      expect(by_name(first, "http.server.requests")).to be_empty
      expect(by_name(first, "rpc.duration")).to be_empty

      second = read(protobuf("second"), at: t0 + 15)
      expect(by_name(second, "http.server.requests").sole).to include("kind" => "counter", "sum" => 30.0, "ts" => t0 + 10)
      histogram = by_name(second, "rpc.duration").sole
      expect(histogram).to include("kind" => "dist", "n" => 4, "sum" => 2000.0)
      expect(histogram).not_to have_key("min")
      expect(Telemetry::Sketch.from_pairs(histogram["sk"]).count).to eq(4)
    end

    it "counts all of a cumulative total that began moments ago, and starts over when the series restarts" do
      point = lambda do |value, start:, at:|
        { "resourceMetrics" => [ { "scopeMetrics" => [ { "metrics" => [ {
          "name" => "c", "sum" => { "aggregationTemporality" => 2, "isMonotonic" => true, "dataPoints" => [
            { "startTimeUnixNano" => (start * 1e9).to_i.to_s, "timeUnixNano" => (at * 1e9).to_i.to_s, "asInt" => value.to_s }
          ] }
        } ] } ] } ] }
      end
      sums = lambda do |doc, at|
        by_name(read(doc, at: at), "c").map { |record| record["sum"] }
      end

      expect(sums.call(point.call(5, start: t0, at: t0 + 10), t0 + 11)).to eq([ 5.0 ])
      expect(sums.call(point.call(8, start: t0, at: t0 + 20), t0 + 21)).to eq([ 3.0 ])
      expect(sums.call(point.call(2, start: t0 + 25, at: t0 + 30), t0 + 31)).to eq([ 2.0 ])
    end
  end
end
