# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Settings", type: :request do
  let(:household) { create_household }
  let(:admin) { create_user(household: household, role: "admin") }

  it "shows retention with defaults and saves overrides and the budget, never the token" do
    get "/api/v1/app_setting", headers: auth_headers(admin)
    expect(json["retention"].find { |r| r["table"] == "spans" }).to include("days" => 7, "overridden" => false)
    expect(json["disk_budget_mb"]).to eq(6144)
    expect(json["horn_connected"]).to be(false)

    patch "/api/v1/app_setting", params: { ntfy_url: "http://ntfy", ntfy_token: "tk_secret", disk_budget_mb: 1024, retention_days: { spans: 3 } },
      headers: auth_headers(admin)
    expect(response).to have_http_status(:ok)
    expect(json).to include("ntfy_url" => "http://ntfy", "ntfy_token_set" => true, "disk_budget_mb" => 1024)
    expect(json.to_s).not_to include("tk_secret")
    expect(json["retention"].find { |r| r["table"] == "spans" }).to include("days" => 3, "overridden" => true)

    patch "/api/v1/app_setting", params: { disk_budget_mb: 10 }, headers: auth_headers(admin)
    expect(response).to have_http_status(:unprocessable_content)
  end

  describe "Triage's embedding model" do
    around do |example|
      previous = ENV.to_h.slice("THINK_URL", "THINK_API_KEY")
      example.run
    ensure
      %w[THINK_URL THINK_API_KEY].each { |name| previous.key?(name) ? ENV[name] = previous[name] : ENV.delete(name) }
    end

    it "is chosen from what think answers for, and cleared by saving it blank" do
      ENV.delete("THINK_URL")
      get "/api/v1/app_setting/think_models", headers: auth_headers(admin)
      expect(response).to have_http_status(:unprocessable_content)
      expect(json["errors"].sole).to start_with("think isn't connected")

      ENV.update("THINK_URL" => "http://think:8081", "THINK_API_KEY" => "tk_think")
      stub_request(:get, "http://think:8081/v1/models").with(headers: { "Authorization" => "Bearer tk_think" })
        .to_return(status: 200, body: { data: [ { id: "qwen-embed" }, { id: "chat" } ] }.to_json, headers: { "Content-Type" => "application/json" })
      get "/api/v1/app_setting/think_models", headers: auth_headers(admin)
      expect(json).to eq("models" => %w[chat qwen-embed])

      patch "/api/v1/app_setting", params: { triage_embedding_model: "qwen-embed" }, headers: auth_headers(admin), as: :json
      expect(json["triage"]).to eq("embedding_model" => "qwen-embed", "think_connected" => true)
      patch "/api/v1/app_setting", params: { triage_embedding_model: "" }, headers: auth_headers(admin), as: :json
      expect(json.dig("triage", "embedding_model")).to be_nil
    end
  end

  it "lists the fog apps removed from Glass and follows one again" do
    AppSetting.current.update!(fog_ignored_apps: %w[syncthing minio])
    get "/api/v1/app_setting", headers: auth_headers(admin)
    expect(json["fog"]["ignored_apps"]).to eq(%w[minio syncthing])

    expect {
      patch "/api/v1/app_setting", params: { fog_ignored_apps: [ "syncthing", "Not A Name" ] }, headers: auth_headers(admin), as: :json
    }.to have_enqueued_job(FogSyncJob)
    expect(json["fog"]["ignored_apps"]).to eq([ "syncthing" ])

    # Saving anything else leaves the list as it is.
    expect { patch "/api/v1/app_setting", params: { disk_budget_mb: 2048 }, headers: auth_headers(admin) }.not_to have_enqueued_job(FogSyncJob)
    expect(AppSetting.current.fog_ignored_apps).to eq([ "syncthing" ])

    patch "/api/v1/app_setting", params: { fog_ignored_apps: [] }, headers: auth_headers(admin), as: :json
    expect(json["fog"]["ignored_apps"]).to eq([])
  end

  it "reports storage by signal" do
    get "/api/v1/storage", headers: auth_headers(admin)
    expect(json["tables"].map { |t| t["table"] }).to include("transactions", "logs")
    expect(json["budget_bytes"]).to eq(6144.megabytes)
  end
end
