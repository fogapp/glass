# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Fog::Outages do
  let(:client) { Fog::McpClient.new(base_url: "http://fog.test:8080", token: "mcp_x") }
  let(:now) { Time.now.utc.change(usec: 0) }

  def answer(outages)
    stub_request(:post, "http://fog.test:8080/mcp").with { |request| JSON.parse(request.body).dig("params", "name") == "fog_postgres_outages" }
      .to_return(status: 200, headers: { "Content-Type" => "application/json" },
        body: { jsonrpc: "2.0", id: 1, result: { structuredContent: { "outages" => outages } } }.to_json)
  end

  def markers = Telemetry::Marker.where(app_id: nil, source: "fog").order(:ts)

  it "marks where each outage began and, once fog has stopped counting, where it ended — once" do
    answer([ { "id" => 4, "startedAt" => (now - 20.minutes).iso8601, "endedAt" => (now - 17.minutes).iso8601, "planned" => false,
               "errors" => { "hook" => 40, "hub" => 12 } },
             { "id" => 5, "startedAt" => (now - 3.minutes).iso8601, "endedAt" => (now - 1.minute).iso8601, "planned" => true,
               "reason" => "new setting", "errors" => {} } ])
    expect(described_class.call(client: client, now: now)).to have_attributes(outages: 2, markers: 3, error: nil)

    expect(markers.map { |marker| [ marker.title, marker.kind, marker.attrs["state"] ] }).to eq([
      [ "Postgres unreachable", "incident", "down" ],
      [ "Postgres back after 3 min", "event", "up" ],
      [ "fog took Postgres down (new setting)", "event", "down" ]
    ])
    expect(markers.second.attrs).to include("outage" => 4, "planned" => false, "errors" => { "hook" => 40, "hub" => 12 },
      "started_at" => (now - 20.minutes).iso8601)

    expect(described_class.call(client: client, now: now).markers).to eq(0)
    expect(described_class.call(client: client, now: now + 3.minutes).markers).to eq(1)
  end

  it "reads them back as disturbances" do
    answer([ { "id" => 4, "startedAt" => (now - 20.minutes).iso8601, "endedAt" => (now - 17.minutes).iso8601, "errors" => { "hook" => 2 } },
             { "id" => 6, "startedAt" => (now - 2.minutes).iso8601 } ])
    described_class.call(client: client, now: now)

    ended, going = Triage::Disturbance.until(Query::Context.new(create_household), to: now)
    expect(ended).to have_attributes(id: "4", from: now - 20.minutes, to: now - 17.minutes, planned: false, counted: { "hook" => 2 })
    expect(going).to have_attributes(id: "6", to: nil)
  end

  it "says so when fog has no record to read" do
    stub_request(:post, "http://fog.test:8080/mcp").to_return(status: 200, headers: { "Content-Type" => "application/json" },
      body: { jsonrpc: "2.0", id: 1, error: { code: -32_602, message: "unknown tool" } }.to_json)
    expect(described_class.call(client: client, now: now)).to have_attributes(markers: 0, error: "fog fog_postgres_outages: unknown tool")
  end
end
