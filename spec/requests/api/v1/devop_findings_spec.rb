# typed: false
# frozen_string_literal: true

require "rails_helper"

# A Triage finding and Devop (devop's docs/submissions.md › Glass's
# Triage): Devop reads Triage itself, so a finding it already keeps an
# issue for is shown as that issue; one it doesn't can be handed over.
RSpec.describe "A Triage finding and Devop", type: :request do
  let(:household) { create_household }
  let(:member) { create_user(household: household) }
  let(:guest) { create_user(household: household, role: "guest") }
  let(:hook) { create_app(household: household, slug: "hook") }
  let(:now) { Time.now.utc }
  let(:range) { { from: (now - 1.hour).to_i, to: now.to_i } }
  let(:devop) { "http://devop/api/v1/submissions" }
  let(:id) do
    get "/api/v1/triage", params: range, headers: auth_headers(member)
    json["findings"].first["id"]
  end
  let(:key) { Devop::TriageReport.key(id) }
  let(:issue) do
    { id: "i1", url: "https://devop.example/issues/i1", state: "open", severity: "critical", muted: false,
      investigation: { status: "running", tier: "frontier", error: nil, finished_at: nil, report: nil }, fix: nil }
  end

  around do |example|
    previous = ENV.to_h.slice("DEVOP_URL", "DEVOP_TOKEN", "GLASS_HOST")
    ENV.update("DEVOP_URL" => "http://devop", "DEVOP_TOKEN" => "devop_spec", "GLASS_HOST" => "glass.example")
    example.run
  ensure
    %w[DEVOP_URL DEVOP_TOKEN GLASS_HOST].each { |name| previous.key?(name) ? ENV[name] = previous[name] : ENV.delete(name) }
  end

  before do
    # Triage's list asks Devop what it already fixed elsewhere.
    stub_request(:get, %r{\Ahttp://devop/api/v1/remedies}).to_return(status: 200, body: { remedies: [] }.to_json,
      headers: { "Content-Type" => "application/json" })
    write_batch(hook, Array.new(5) do |index|
      { t: "txn", ts: (now - (index + 1).minutes).to_f, kind: "request", name: "Wants#create", trace: SecureRandom.hex(16),
        span: SecureRandom.hex(8), dur: 20.0, status: "error", http: 500, error: "Boom" }
    end)
  end

  it "names a finding the way Devop does: triage and a digest of Glass's id" do
    expect(Devop::TriageReport.key("WyJmYWlsaW5nIiwiaHViIiwiam9iIiwiU3luY0pvYiJd")).to eq("triage:e20e2d37f62cd0360791af024e805d07")
  end

  it "shows the issue Devop already keeps for a finding it found itself, even to a guest" do
    stub_request(:get, "#{devop}/#{key}").with(headers: { "Authorization" => "Bearer devop_spec" })
      .to_return(status: 200, body: { key: key, state: "watched", submitted_at: nil, issue: issue }.to_json,
        headers: { "Content-Type" => "application/json" })

    get "/api/v1/triage/#{id}/devop", headers: auth_headers(guest)
    expect(response).to have_http_status(:ok)
    expect(json).to include("connected" => true, "key" => key)
    expect(json["submission"]).to include("state" => "watched", "submitted_at" => nil)
    expect(json.dig("submission", "issue")).to include("url" => "https://devop.example/issues/i1", "state" => "open")
    expect(json.dig("submission", "issue", "investigation")).to include("status" => "running")
  end

  it "hands over one Devop doesn't have, worked up over the range being looked at, and takes it back" do
    stub_request(:get, "#{devop}/#{key}").to_return(status: 404, body: { errors: [ "nothing was submitted" ] }.to_json)
    get "/api/v1/triage/#{id}/devop", headers: auth_headers(member)
    expect(json).to eq("connected" => true, "key" => key, "submission" => nil)

    sent = nil
    stub_request(:put, "#{devop}/#{key}").with { |request| sent = JSON.parse(request.body) }
      .to_return(status: 201, body: { key: key, state: "standing", submitted_at: "2026-12-04T10:00:00Z", issue: issue }.to_json,
        headers: { "Content-Type" => "application/json" })
    put "/api/v1/triage/#{id}/devop", params: range, headers: auth_headers(member), as: :json
    expect(response).to have_http_status(:ok)
    expect(json.dig("submission", "state")).to eq("standing")
    expect(sent).to include("title" => "hook · Wants#create is failing", "severity" => "critical", "app" => "hook")
    expect(sent["summary"]).to end_with("Handed over from Glass's Triage.")
    expect(sent["details"]).to start_with("# hook · Wants#create is failing")
    expect(sent["link"]).to eq("https://glass.example/triage/#{id}?range=#{range[:from]}-#{range[:to]}")
    expect(sent["facts"].first).to match("label" => "Glass's score", "value" => /\A\d+ of 100\z/)
    # The problem with the app taken out, for Devop to say later what it fixed under it.
    expect(sent["signature"]).to match(/\Asig:\h{32}\z/)
    expect(ActivityEntry.where(event: "devop.submitted").sole.summary).to include("a Triage finding (hook · Wants#create is failing)")

    stub_request(:delete, "#{devop}/#{key}").to_return(status: 200, body: { key: key, state: "withdrawn", issue: nil }.to_json,
      headers: { "Content-Type" => "application/json" })
    delete "/api/v1/triage/#{id}/devop", headers: auth_headers(member)
    expect(json.dig("submission", "state")).to eq("withdrawn")
  end

  it "hands over nothing that no longer stands out, nor anything for a guest, nor without Devop" do
    calm = Triage::Subject.new(kind: Triage::Kind::Regression, app: "hook", work: "request", name: "Wants#create").id
    put "/api/v1/triage/#{calm}/devop", params: range, headers: auth_headers(member), as: :json
    expect(response).to have_http_status(:not_found)
    expect(json["errors"].first).to include("no longer stands out")

    put "/api/v1/triage/#{id}/devop", params: range, headers: auth_headers(guest), as: :json
    expect(response).to have_http_status(:forbidden)

    get "/api/v1/triage/garbage/devop", headers: auth_headers(member)
    expect(response).to have_http_status(:not_found)

    ENV.delete("DEVOP_URL")
    get "/api/v1/triage/#{id}/devop", headers: auth_headers(member)
    expect(json).to eq("connected" => false, "key" => key, "submission" => nil)
    put "/api/v1/triage/#{id}/devop", params: range, headers: auth_headers(member), as: :json
    expect(response).to have_http_status(:unprocessable_content)
    expect(json["errors"].first).to include("Devop is not connected")
  end
end
