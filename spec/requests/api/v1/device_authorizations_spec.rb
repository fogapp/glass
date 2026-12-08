# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe "A machine connecting itself", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let!(:household) { create_household }
  let(:admin) { create_user(household: household, role: "admin") }
  let(:member) { create_user(household: household, role: "member") }

  def start
    post "/api/v1/device_authorizations", params: { client: "think", device: "msix", app: "think" }
    expect(response).to have_http_status(:created)
    json
  end

  def collect(device_code)
    post "/api/v1/device_authorizations/token", params: { device_code: device_code }
  end

  it "asks for a code, waits for a person, and collects a key of its own once" do
    started = start
    expect(started["user_code"]).to match(/\A[A-Z]{4}-[A-Z]{4}\z/)
    expect(started["device_code"]).to start_with("glass_dev_")
    expect(started["verification_uri_complete"]).to end_with("/connect?code=#{started['user_code']}")
    expect(started).to include("expires_in" => 600, "interval" => 5)

    collect(started["device_code"])
    expect(response).to have_http_status(:accepted)
    expect(json).to eq("status" => "pending")

    # The person sees what's asking, typing the code however they like.
    get "/api/v1/device_authorizations/#{started['user_code'].downcase.delete('-')}", headers: auth_headers(admin)
    expect(json).to include("client" => "think", "device" => "msix", "app" => "think", "app_exists" => false, "status" => "pending")

    post "/api/v1/device_authorizations/#{started['user_code']}/approve", headers: auth_headers(admin)
    expect(response).to have_http_status(:ok)

    collect(started["device_code"])
    expect(response).to have_http_status(:ok)
    expect(json["ingest_key"]).to start_with("glass_ing_")
    expect(json["app"]).to eq("think")
    key = IngestKey.authenticate(json["ingest_key"])
    expect(key.name).to eq("think on msix")
    expect(key.app.slug).to eq("think")

    # Once: the device code is spent.
    collect(started["device_code"])
    expect(response).to have_http_status(:gone)
  end

  it "adds the key to the app that's there" do
    app = household.apps.create!(name: "think", slug: "think")
    started = start
    post "/api/v1/device_authorizations/#{started['user_code']}/approve", headers: auth_headers(admin)
    collect(started["device_code"])
    expect(IngestKey.authenticate(json["ingest_key"]).app).to eq(app)
    expect(household.apps.count).to eq(1)
  end

  it "tells the machine when it was turned down, or waited too long" do
    started = start
    post "/api/v1/device_authorizations/#{started['user_code']}/deny", headers: auth_headers(admin)
    collect(started["device_code"])
    expect(response).to have_http_status(:forbidden)
    expect(json["errors"].first).to include("turned this machine down")

    late = start
    travel DeviceAuthorization::LIFETIME + 1.second do
      collect(late["device_code"])
      expect(response).to have_http_status(:gone)
      post "/api/v1/device_authorizations/#{late['user_code']}/approve", headers: auth_headers(admin)
      expect(response).to have_http_status(:gone)
    end
  end

  it "is an admin's to decide, and a device code nobody issued collects nothing" do
    started = start
    post "/api/v1/device_authorizations/#{started['user_code']}/approve", headers: auth_headers(member)
    expect(response).to have_http_status(:forbidden)
    post "/api/v1/device_authorizations/#{started['user_code']}/approve"
    expect(response).to have_http_status(:unauthorized)

    collect("glass_dev_#{'0' * 48}")
    expect(response).to have_http_status(:not_found)
    get "/api/v1/device_authorizations/ZZZZ-ZZZZ", headers: auth_headers(admin)
    expect(response).to have_http_status(:not_found)
  end
end
