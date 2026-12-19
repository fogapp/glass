# typed: false
# frozen_string_literal: true

require "rails_helper"

# fog-pages/1 (fog's docs/pages-contract.md): what one of Glass's pages says,
# for another app given its link. Only fog asks.
RSpec.describe "fog reading Glass's pages", type: :request do
  let(:token) { "fog-test-token" }
  let!(:household) { create_household }
  let(:hook) { create_app(household: household, slug: "hook") }
  let(:now) { Time.now.utc }
  let(:dave) { "person:01HOME/01DAVE" }
  let(:kim) { "person:01HOME/01KIM" }

  around do |example|
    previous = ENV["FOG_API_TOKEN"]
    ENV["FOG_API_TOKEN"] = token
    example.run
  ensure
    previous.nil? ? ENV.delete("FOG_API_TOKEN") : ENV["FOG_API_TOKEN"] = previous
  end

  before do
    write_batch(hook, Array.new(4) { |index|
      wire_txn(at: now - 60 - index, name: "SyncJob", dur: 50.0, kind: "job", status: "error", error: "Timeout::Error")
    })
  end

  def read(path, query: nil, headers: { "Authorization" => "Bearer #{token}" })
    post "/fog/pages", params: { path: path, query: query, for: [ { address: dave, sub: dave, roles: [ "member" ], poster: true },
                                                                  { address: kim, sub: kim, roles: [ "admin" ] } ] }.compact,
      headers: headers, as: :json
  end

  def finding_id
    window = Triage::Window.around(from: now - 1.day, to: now)
    Triage.report(household, window: window).findings.find { |one| one.subject.kind == Triage::Kind::Failing }.subject.id
  end

  it "refuses anyone but fog" do
    read("/triage/#{finding_id}", headers: { "Authorization" => "Bearer nope" })
    expect(response).to have_http_status(:unauthorized)
  end

  it "says what a finding says, as Triage's brief, for everybody fog asked about" do
    read("/triage/#{finding_id}")
    expect(response).to have_http_status(:ok)
    expect(json).to include("title" => "hook · SyncJob is failing", "kind" => "finding", "seen_by" => [ dave, kim ])
    expect(json["text"]).to start_with("# hook · SyncJob is failing")
    expect(json["text"]).to include("| Timeout::Error | 4 |")
  end

  it "says what needs fixing in an app, from any page of it" do
    read("/apps/hook/endpoints/SyncJob")
    expect(response).to have_http_status(:ok)
    expect(json).to include("title" => "hook", "kind" => "app")
    expect(json["text"]).to include("What needs fixing in hook", "critical: hook · SyncJob is failing")
  end

  it "says what a monitor says" do
    rule = household.monitors.create!(name: "hook is slow", kind: "threshold", comparison: "gt", threshold: 100, window_seconds: 300,
      for_seconds: 0, notify: false, query: { "source" => "transactions", "filter" => "app:hook", "compute" => "p95(duration)" })
    read("/monitors/#{rule.id}")
    expect(response).to have_http_status(:ok)
    expect(json).to include("title" => "hook is slow", "kind" => "monitor")
    expect(json["text"]).to include("Condition:")
  end

  it "says what can be read, of a page it doesn't, and of one that isn't there" do
    read("/settings")
    expect(response).to have_http_status(:not_found)
    expect(json).to eq("errors" => [ "Of Glass, a finding in Triage, an app or a monitor can be read from its link." ])
    read("/apps/syncthing")
    expect(json).to eq("errors" => [ "No app by that name reports to Glass." ])
    read("/triage/nope")
    expect(json).to eq("errors" => [ "That finding isn't one Glass knows, or it no longer stands out." ])
    read("/monitors/#{SecureRandom.uuid}")
    expect(json).to eq("errors" => [ "There is no such monitor in Glass." ])
  end
end
