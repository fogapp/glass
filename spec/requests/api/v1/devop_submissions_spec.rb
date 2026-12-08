# typed: false
# frozen_string_literal: true

require "rails_helper"

# An error-level log line handed to Devop (Devop::Handover): Glass finds the
# line again, says what it has around it, and reads back Devop's answer.
RSpec.describe "Handing a log line to Devop", type: :request do
  let(:household) { create_household }
  let(:member) { create_user(household: household) }
  let(:hub) { create_app(household: household, slug: "hub") }
  let(:at) { Time.now.utc - 5.minutes }
  let(:trace) { SecureRandom.hex(16) }
  let(:message) { %(FeedController#index failed: undefined method `name' for nil) }
  let(:devop) { "http://devop/api/v1/submissions" }
  let(:standing) do
    { key: "ignored", state: "standing", severity: "warning", submitted_at: "2026-11-19T18:04:11Z", last_submitted_at: "2026-11-19T18:04:11Z",
      withdrawn_at: nil,
      issue: { id: "i1", url: "https://devop.example/issues/i1", state: "open", severity: "warning", muted: false,
               investigation: { status: "succeeded", tier: "frontier", error: nil, finished_at: "2026-11-19T18:09:00Z",
                                report: { summary: "A feed with no author", cause: "feed.author is nil for imported feeds",
                                          classification: "code", confidence: "supported", evidence: [ { claim: "x", source: "y" } ] } },
               fix: { kind: "fix", state: "proposed", outcome: nil, title: "Guard a feed with no author", pull_url: "javascript:alert(1)" } } }
  end

  around do |example|
    previous = ENV.to_h.slice("DEVOP_URL", "DEVOP_TOKEN", "GLASS_HOST")
    ENV.update("DEVOP_URL" => "http://devop", "DEVOP_TOKEN" => "devop_spec", "GLASS_HOST" => "glass.example")
    example.run
  ensure
    %w[DEVOP_URL DEVOP_TOKEN GLASS_HOST].each { |name| previous.key?(name) ? ENV[name] = previous[name] : ENV.delete(name) }
  end

  before do
    write_batch(hub, [
      wire_txn(at: at - 0.2, name: "FeedController#index", trace: trace, status: "error", http: 500, error: "NoMethodError"),
      wire_log("Started GET /feed", at: at - 0.1, trace: trace),
      wire_log(message, at: at, lvl: "error", trace: trace, attrs: { feed_id: 7 }),
      wire_log(message, at: at - 2.minutes, lvl: "error"),
      wire_log("all quiet", at: at - 1.minute)
    ])
  end

  def line(text = message, level: "error")
    row = Telemetry::LogLine.where(message: text, level: level).order(ts: :desc).first
    { app: "hub", ts: row.ts.to_f }
  end

  def key = Devop::LogReport.key("hub", message)

  it "says Devop has nothing on a line never handed over, and names the key" do
    asked = stub_request(:get, "#{devop}/#{key}").with(headers: { "Authorization" => "Bearer devop_spec" })
      .to_return(status: 404, body: { errors: [ "nothing was submitted" ] }.to_json)
    get "/api/v1/devop/submission", params: line, headers: auth_headers(member)
    expect(response).to have_http_status(:ok)
    expect(json).to eq("connected" => true, "key" => key, "submission" => nil)
    expect(key).to match(/\Alog:hub:\h{16}\z/)
    expect(asked).to have_been_requested
  end

  it "hands over the line with what Glass has around it, and reads back only what the console shows" do
    sent = nil
    stub_request(:put, "#{devop}/#{key}").with { |request| sent = JSON.parse(request.body) }
      .to_return(status: 201, body: standing.to_json, headers: { "Content-Type" => "application/json" })

    put "/api/v1/devop/submission", params: line, headers: auth_headers(member), as: :json
    expect(response).to have_http_status(:ok)

    expect(sent).to include("title" => "hub · #{message}", "severity" => "warning", "app" => "hub")
    expect(sent["summary"]).to include("2 times in the last day")
    expect(sent["link"]).to match(%r{\Ahttps://glass\.example/logs\?line=hub%40[\d.]+~#{Devop::LogReport.mark(message)}&range=\d+-\d+\z})
    expect(sent["facts"]).to include({ "label" => "Level", "value" => "error" }, { "label" => "Trace", "value" => Traces::Lookup.normalize(trace) },
      { "label" => "Occurrences, last day", "value" => "2" })
    details = sent["details"]
    expect(details).to include("## The line", message, "feed_id: 7")
    expect(details).to include("## The request or job that wrote it", "hub request FeedController#index", "HTTP 500", "error: NoMethodError")
    expect(details).to include("## Everything logged under the same trace", "Started GET /feed")
    expect(details).not_to include("all quiet")
    expect(details.lines.grep(/\A> /).size).to eq(1)

    expect(json).to include("connected" => true, "key" => key)
    expect(json["submission"]).to include("state" => "standing", "severity" => "warning", "withdrawn_at" => nil)
    expect(json.dig("submission", "issue")).to include("url" => "https://devop.example/issues/i1", "state" => "open")
    expect(json.dig("submission", "issue", "investigation")).to eq("status" => "succeeded", "error" => nil,
      "finished_at" => Time.utc(2026, 11, 19, 18, 9).to_f, "summary" => "A feed with no author",
      "cause" => "feed.author is nil for imported feeds", "classification" => "code", "confidence" => "supported")
    # An address that is not a web address is not passed on as one.
    expect(json.dig("submission", "issue", "fix")).to include("state" => "proposed", "pull_url" => nil)
    expect(ActivityEntry.where(event: "devop.submitted").sole.summary).to include(member.name, "hub")
  end

  it "says what the same process logged around a line with no trace" do
    sent = nil
    stub_request(:put, "#{devop}/#{key}").with { |request| sent = JSON.parse(request.body) }.to_return(status: 200, body: standing.to_json)
    untraced = Telemetry::LogLine.where(message: message, trace_id: nil).sole
    write_batch(hub, [ wire_log("retrying the feed fetch", at: untraced.ts - 3, lvl: "warn") ])

    put "/api/v1/devop/submission", params: { app: "hub", ts: untraced.ts.to_f }, headers: auth_headers(member), as: :json
    expect(response).to have_http_status(:ok)
    expect(sent["details"]).to include("What the same process logged in the 30 seconds before", "retrying the feed fetch")
    expect(sent["details"]).not_to include("The request or job that wrote it")
    expect(sent["signature"]).to eq(Triage::Signature.of(Triage::Signature::Family::Log, message).key)
  end

  it "tells apart two lines written in the same instant by the mark of their message" do
    write_batch(hub, [ wire_log("Performed FeedJob in 12ms", at: at) ])
    twin = { app: "hub", ts: line[:ts] }
    marks = [ message, "Performed FeedJob in 12ms" ].map { |text| Devop::LogReport.mark(text) }
    # The console's lineMark, pinned to the same vectors (lib/logLine.test.ts).
    expect([ "", "a", "héllo ✓ 😀" ].map { |text| Devop::LogReport.mark(text) }).to eq(%w[811c9dc5 e40c292c 00b7bc6b])

    stub_request(:get, "#{devop}/#{key}").to_return(status: 404, body: "{}")
    get "/api/v1/devop/submission", params: twin.merge(mark: marks.first), headers: auth_headers(member)
    expect(json).to include("key" => key)
    put "/api/v1/devop/submission", params: twin.merge(mark: marks.last), headers: auth_headers(member), as: :json
    expect(response).to have_http_status(:unprocessable_content)
  end

  it "still tells them apart when the time comes back a float's last bit off" do
    write_batch(hub, [ wire_log("Performed FeedJob in 12ms", at: at) ])
    put "/api/v1/devop/submission", params: { app: "hub", ts: line[:ts].next_float, mark: Devop::LogReport.mark("Performed FeedJob in 12ms") },
      headers: auth_headers(member), as: :json
    expect(response).to have_http_status(:unprocessable_content)
    expect(json["errors"]).to eq([ "Only an error or fatal line can be handed to Devop" ])
  end

  it "withdraws it" do
    withdrawn = stub_request(:delete, "#{devop}/#{key}").to_return(status: 200, body: standing.merge(state: "withdrawn", issue: nil).to_json)
    delete "/api/v1/devop/submission", params: line, headers: auth_headers(member)
    expect(response).to have_http_status(:ok)
    expect(json.dig("submission", "state")).to eq("withdrawn")
    expect(withdrawn).to have_been_requested
    expect(ActivityEntry.where(event: "devop.withdrawn").count).to eq(1)
  end

  it "hands over only an error, only a line that exists, and never for a guest" do
    put "/api/v1/devop/submission", params: line("all quiet", level: "info"), headers: auth_headers(member), as: :json
    expect(response).to have_http_status(:unprocessable_content)
    expect(json["errors"]).to eq([ "Only an error or fatal line can be handed to Devop" ])

    put "/api/v1/devop/submission", params: { app: "hub", ts: (at - 3.hours).to_f }, headers: auth_headers(member), as: :json
    expect(response).to have_http_status(:not_found)

    put "/api/v1/devop/submission", params: { app: "hub", ts: "soon" }, headers: auth_headers(member), as: :json
    expect(response).to have_http_status(:unprocessable_content)

    guest = create_user(household: household, role: "guest")
    put "/api/v1/devop/submission", params: line, headers: auth_headers(guest), as: :json
    expect(response).to have_http_status(:forbidden)
    expect(a_request(:any, /devop/)).not_to have_been_made
  end

  it "does not find another household's line" do
    other = create_user(household: create_household)
    get "/api/v1/devop/submission", params: line, headers: auth_headers(other)
    expect(response).to have_http_status(:not_found)
  end

  it "answers 502 with Devop's failure when Devop cannot be asked" do
    stub_request(:get, "#{devop}/#{key}").to_return(status: 403, body: { errors: [ "no" ] }.to_json)
    get "/api/v1/devop/submission", params: line, headers: auth_headers(member)
    expect(response).to have_http_status(:bad_gateway)
    expect(json["errors"].first).to include("Devop rejected our credentials")
  end

  context "when Devop is not connected" do
    before { ENV.delete("DEVOP_TOKEN") }

    it "says so without asking anyone, and refuses to hand over" do
      get "/api/v1/devop/submission", params: line, headers: auth_headers(member)
      expect(json).to eq("connected" => false, "key" => key, "submission" => nil)

      put "/api/v1/devop/submission", params: line, headers: auth_headers(member), as: :json
      expect(response).to have_http_status(:unprocessable_content)
      expect(json["errors"].first).to include("Devop is not connected")
    end
  end
end
