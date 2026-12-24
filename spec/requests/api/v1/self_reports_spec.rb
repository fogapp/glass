# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Glass reporting itself", type: :request do
  let(:household) { create_household }
  let(:admin) { create_user(household: household, role: "admin") }
  let(:member) { create_user(household: household, role: "member") }

  around do |example|
    url = ENV.delete("GLASS_URL")
    key = ENV.delete("GLASS_API_KEY")
    example.run
  ensure
    url ? ENV["GLASS_URL"] = url : ENV.delete("GLASS_URL")
    key ? ENV["GLASS_API_KEY"] = key : ENV.delete("GLASS_API_KEY")
  end

  it "mints a key for Glass's own app and keeps it, and revokes it when switched off" do
    get "/api/v1/self_report", headers: auth_headers(member)
    expect(json).to include("on" => false, "env" => false, "app" => nil)

    put "/api/v1/self_report", params: { on: true }, headers: auth_headers(admin)
    expect(response).to have_http_status(:ok)
    expect(json).to include("on" => true, "env" => false)
    expect(json["app"]).to include("slug" => "glass", "name" => "Glass")

    setting = AppSetting.current
    key = setting.self_report_key
    expect(key.name).to eq("Glass itself")
    expect(IngestKey.authenticate(setting.self_report_token)).to eq(key)
    expect(setting.self_report_url).to eq("http://www.example.com")
    expect(json.to_s).not_to include(setting.self_report_token)

    # Switching it on again keeps the one key.
    put "/api/v1/self_report", params: { on: true }, headers: auth_headers(admin)
    expect(IngestKey.where(app: key.app).count).to eq(1)

    put "/api/v1/self_report", params: { on: false }, headers: auth_headers(admin)
    expect(json).to include("on" => false)
    expect(json["app"]).to include("slug" => "glass")
    expect(key.reload).to be_revoked
    expect(AppSetting.current).to have_attributes(self_report_key: nil, self_report_token: nil, self_report_url: nil)
  end

  it "reports as the app fog already syncs for Glass, at the address fog gave it" do
    app = create_app(household: household, slug: "observability")
    app.update!(fog_name: "glass")
    ENV["GLASS_URL"] = "http://glass"

    put "/api/v1/self_report", params: { on: true }, headers: auth_headers(admin)
    expect(json["app"]).to include("id" => app.id)
    expect(AppSetting.current.self_report_url).to eq("http://glass")
  end

  it "is off once its key is revoked in the app's key list" do
    put "/api/v1/self_report", params: { on: true }, headers: auth_headers(admin)
    AppSetting.current.self_report_key.revoke!

    get "/api/v1/self_report", headers: auth_headers(admin)
    expect(json).to include("on" => false)
  end

  it "says so, and changes nothing, when Glass reports with a key from its environment" do
    app = create_app(household: household, slug: "glass")
    ENV["GLASS_API_KEY"] = IngestKey.generate(app: app, name: "env").token

    get "/api/v1/self_report", headers: auth_headers(member)
    expect(json).to include("on" => true, "env" => true)
    expect(json["app"]).to include("id" => app.id)

    put "/api/v1/self_report", params: { on: false }, headers: auth_headers(admin)
    expect(response).to have_http_status(:unprocessable_content)
    expect(json["errors"].first).to include("GLASS_API_KEY")
  end

  it "lets only an admin switch it" do
    put "/api/v1/self_report", params: { on: true }, headers: auth_headers(member)
    expect(response).to have_http_status(:forbidden)
    expect(AppSetting.current.self_report_key).to be_nil
  end
end
