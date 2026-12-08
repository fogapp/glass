# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Fog::Stdout do
  let(:household) { create_household }
  let(:client) { Fog::McpClient.new(base_url: "http://fog.test:8080", token: "mcp_x") }
  # Recent, not the night itself: telemetry only has partitions around today.
  let(:now) { Time.now.utc.change(usec: 0) }
  let!(:app) do
    App.adopt_from_fog!(household, "stream", create: true).tap do |made|
      made.update_columns(fog_state: { "state" => "running", "rev" => 3 })
    end
  end

  def rpc(result)
    { status: 200, body: { jsonrpc: "2.0", id: 1, result: { structuredContent: result } }.to_json, headers: { "Content-Type" => "application/json" } }
  end

  def request_line(time, path, dur:, bytes:, level: "INFO")
    { "time" => time, "fields" => { "time" => time, "level" => level, "msg" => "Request", "method" => "GET", "path" => path,
                                     "status" => 200, "dur" => dur, "resp_content_length" => bytes, "remote_addr" => "192.168.1.45" } }
  end

  # A Docker stamp `seconds` into the two minutes before now.
  def stamp(seconds)
    (now - 120 + seconds.to_s.to_r).iso8601(1)
  end

  def stub_lines(answer, &asked)
    stub_request(:post, "http://fog.test:8080/mcp").with { |request|
      params = JSON.parse(request.body)["params"]
      params["name"] == "fog_app_log_lines" && (asked.nil? || asked.call(params["arguments"]))
    }.to_return(rpc(answer))
  end

  # The Invite on 2026-11-28: segments handed off in 3 ms by Rails, and
  # 27–29 s on the wire, which only Thruster's line says.
  it "keeps the slow and large transfers and the warnings, as logs of the app, and carries on from where it got to" do
    stub_lines({ "container" => "18fca90e43492e8c", "next" => "2026-11-28T03:37:41Z", "lines" => [
      request_line(stamp(0.1), "/media/s/t/hls/seg-561.m4s", dur: 29_100, bytes: 15_200_000),
      request_line(stamp(1.9), "/api/v1/remote/commands", dur: 8, bytes: 120),
      request_line(stamp(26.9), "/media/s/t/hls/seg-562.m4s", dur: 26_800, bytes: 1_500),
      request_line(stamp(27), "/up", dur: 2, bytes: 73, level: "WARN"),
      { "time" => stamp(35), "fields" => { "level" => "INFO", "msg" => "Server started" } },
      { "time" => "not a time", "fields" => { "level" => "ERROR", "msg" => "x" } }
    ] }) { |arguments| !arguments.key?("since") }

    result = described_class.call(household: household, client: client, now: now)
    expect(result).to have_attributes(apps: 1, lines: 6, kept: 3, error: nil)

    logs = Telemetry::LogLine.where(app_id: app.telemetry_id).order(:ts)
    expect(logs.map(&:message)).to eq([
      "GET /media/s/t/hls/seg-561.m4s 200: 15.2 MB in 29.1 s (4.2 Mb/s)",
      "GET /media/s/t/hls/seg-562.m4s 200: 0.0 MB in 26.8 s (0.0 Mb/s)",
      "GET /up 200: 0.0 MB in 0.0 s"
    ])
    expect(logs.map(&:level)).to eq(%w[info info warn])
    expect(logs.first).to have_attributes(source: "stdout", process: "stdout", host: "18fca90e4349")
    expect(logs.first.ts).to be_within(0.001).of(now - 120 + 0.1), "Docker's stamp, not when Glass read it"
    expect(logs.first.attrs).to include("dur" => 29_100, "resp_content_length" => 15_200_000, "remote_addr" => "192.168.1.45")
    expect(logs.first.attrs).not_to have_key("msg")
    expect(app.reload.fog_state).to include("stdout_since" => "2026-11-28T03:37:41Z", "rev" => 3)

    stub_lines({ "container" => "18fca90e43492e8c", "next" => "2026-11-28T03:37:41Z", "lines" => [] }) { |arguments|
      arguments["since"] == "2026-11-28T03:37:41Z"
    }
    expect(described_class.call(household: household, client: client, now: now + 60)).to have_attributes(lines: 0, kept: 0)
  end

  it "reads only apps fog says are running, and stops the pass at a fog without the tool" do
    App.adopt_from_fog!(household, "hook", create: true).update_columns(fog_state: { "state" => "exited" })
    stub_request(:post, "http://fog.test:8080/mcp").to_return(
      { status: 200, body: { jsonrpc: "2.0", id: 1, error: { code: -32_602, message: "unknown tool \"fog_app_log_lines\"" } }.to_json,
        headers: { "Content-Type" => "application/json" } }
    )
    result = described_class.call(household: household, client: client, now: now)
    expect(result.apps).to eq(1)
    expect(result.error).to include("unknown tool")
    expect(app.reload.fog_state).not_to have_key("stdout_since")
  end

  it "keeps its cursor through a roster pass" do
    app.update_columns(fog_state: app.fog_state.merge("stdout_since" => "2026-11-28T03:37:41Z"))
    stub_request(:post, "http://fog.test:8080/mcp").with { |request| JSON.parse(request.body).dig("params", "name") == "fog_apps_list" }
      .to_return(rpc({ "apps" => [ { "name" => "stream", "state" => "running", "healthy" => true, "currentRev" => 4 } ] }))
    stub_request(:post, "http://fog.test:8080/mcp").with { |request| JSON.parse(request.body).dig("params", "name") == "fog_app_get" }
      .to_return(rpc({ "deploys" => [] }))
    Fog::Sync.call(household: household, client: client, now: now)
    expect(app.reload.fog_state).to include("stdout_since" => "2026-11-28T03:37:41Z", "rev" => 4)
  end
end
