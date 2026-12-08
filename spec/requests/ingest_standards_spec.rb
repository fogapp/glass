# typed: false
# frozen_string_literal: true

require "rails_helper"

# InfluxDB line protocol and OTLP/HTTP metrics: docs/ingest-standards.md.
RSpec.describe "Ingest from standard senders", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:household) { create_household }
  let(:reporting_app) { create_app(household: household) }
  let(:key) { ingest_key_for(reporting_app) }
  let(:series) { Telemetry::MetricSeries.where(app_id: reporting_app.telemetry_id) }

  def points_of(name)
    Telemetry::MetricPoint.where(series_id: series.where(name: name).select(:id)).order(:ts)
  end

  describe "InfluxDB line protocol" do
    let(:lines) { "cpustat,host=fog,object=qemu cpu=0.25,maxcpu=8i #{Time.now.to_i}\nmemory,host=fog mem=20" }

    it "writes through the v2 API with a Token, as Proxmox does" do
      post "/ingest/influx/api/v2/write?org=home&bucket=proxmox&precision=s", params: lines,
        headers: { "Authorization" => "Token #{key.token}", "Content-Type" => "text/plain; charset=utf-8" }

      expect(response).to have_http_status(:no_content)
      expect(series.pluck(:name, :kind)).to contain_exactly(%w[cpustat.cpu gauge], %w[cpustat.maxcpu gauge],
        %w[memory.mem gauge])
      expect(series.find_by(name: "cpustat.cpu").tags).to eq("host" => "fog", "object" => "qemu")
      expect(points_of("cpustat.maxcpu").sole).to have_attributes(n: 1, last: 8.0)
      expect(Telemetry::AgentProcess.where(app_id: reporting_app.telemetry_id).sole).to have_attributes(kind: "influx", pid: 0)
    end

    it "writes through the v1 API with basic auth, gzipped, as Telegraf does" do
      credentials = Base64.strict_encode64("telegraf:#{key.token}")
      post "/ingest/influx/write?db=telegraf&precision=s", params: Zlib.gzip(lines),
        headers: { "Authorization" => "Basic #{credentials}", "Content-Encoding" => "gzip" }

      expect(response).to have_http_status(:no_content)
      expect(points_of("memory.mem").sole).to have_attributes(last: 20.0)
    end

    it "refuses a missing or wrong key in InfluxDB's own error shape" do
      post "/ingest/influx/api/v2/write", params: lines
      expect(response).to have_http_status(:unauthorized)
      expect(json).to include("code" => "unauthorized")

      post "/ingest/influx/api/v2/write", params: lines, headers: { "Authorization" => "Token glass_ing_#{'0' * 48}" }
      expect(response).to have_http_status(:unauthorized)
    end

    it "answers 400 when nothing in the body is line protocol, and for a precision it does not know" do
      post "/ingest/influx/api/v2/write", params: "not line protocol", headers: { "Authorization" => "Token #{key.token}" }
      expect(response).to have_http_status(:bad_request)
      expect(json).to include("code" => "invalid")

      post "/ingest/influx/api/v2/write?precision=weeks", params: lines, headers: { "Authorization" => "Token #{key.token}" }
      expect(response).to have_http_status(:bad_request)
    end

    it "rate limits with Retry-After" do
      stub_const("Ingest::RateLimiter::MAX_BATCHES", 1)
      2.times { post "/ingest/influx/write", params: lines, headers: { "Authorization" => "Bearer #{key.token}" } }
      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers["Retry-After"].to_i).to be_between(1, 60)
    end

    it "answers a ping" do
      get "/ingest/influx/ping"
      expect(response).to have_http_status(:no_content)
    end
  end

  describe "OTLP/HTTP metrics" do
    let(:fixtures) { Rails.root.join("spec/fixtures/ingest/otlp") }

    around { |example| travel_to(Time.at(1_790_000_005).utc) { example.run } }

    def export(name, type: "application/x-protobuf", token: key.token, gzip: false)
      body = type == "application/json" ? fixtures.join("#{name}.json").read : fixtures.join("#{name}.pb").binread
      headers = { "Content-Type" => type }
      headers["Authorization"] = "Bearer #{token}" if token
      headers["Content-Encoding"] = "gzip" if gzip
      post "/ingest/otlp/v1/metrics", params: gzip ? Zlib.gzip(body) : body, headers: headers
    end

    it "writes a protobuf export and answers an ExportMetricsServiceResponse with its partial success" do
      export("first", gzip: true)

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/x-protobuf")
      reply = response.body.b
      # partial_success { rejected_data_points: 1, error_message: … }
      expect(reply.bytes.first(4)).to eq([ 0x0a, reply.bytesize - 2, 0x08, 1 ])

      expect(points_of("http.server.duration").sole).to have_attributes(n: 4, sum: 250.0)
      expect(Telemetry::AgentProcess.where(app_id: reporting_app.telemetry_id).sole)
        .to have_attributes(kind: "checkout", host: "box1", pid: 4242, release: "1.2.3")
    end

    it "writes a JSON export and answers in JSON" do
      export("first", type: "application/json")
      expect(response).to have_http_status(:ok)
      expect(json).to eq("partialSuccess" => { "rejectedDataPoints" => "1",
                                               "errorMessage" => "1 data points had no value or no usable name" })
      expect(points_of("jobs.done").sole).to have_attributes(sum: 3.0)
    end

    it "turns cumulative totals into increments across exports" do
      export("first")
      travel 10.seconds
      export("second")

      expect(points_of("http.server.requests").map(&:sum)).to eq([ 30.0 ])
      expect(series.find_by(name: "http.server.requests")).to have_attributes(kind: "counter", unit: "{request}")
    end

    it "refuses without a key, a body it cannot read, and a type it does not speak" do
      export("first", token: nil)
      expect(response).to have_http_status(:unauthorized)

      post "/ingest/otlp/v1/metrics", params: "\x0a\xff".b,
        headers: { "Content-Type" => "application/x-protobuf", "Authorization" => "Bearer #{key.token}" }
      expect(response).to have_http_status(:bad_request)
      expect(response.media_type).to eq("application/x-protobuf")

      post "/ingest/otlp/v1/metrics", params: "x", headers: { "Content-Type" => "text/plain", "Authorization" => "Bearer #{key.token}" }
      expect(response).to have_http_status(:unsupported_media_type)
    end
  end
end
