# typed: false
# frozen_string_literal: true

require "rails_helper"

# fog:docs/integrations-contract.md, "From an app's own pages": Glass offers
# to connect the apps fog names, with fog stubbed at its address.
RSpec.describe "Apps fog can connect Glass to", type: :request do
  let(:household) { create_household }
  let(:admin) { create_user(household: household, role: "admin") }
  let(:member) { create_user(household: household) }
  let(:fog) { "http://fog.test:8080" }
  let(:issuer) { "https://fog.home.test" }
  let(:link) { "https://fog.home.test/apps/immich/integrations?connect=glass" }

  before do
    stub_const("ENV", ENV.to_h.merge("FOG_API_TOKEN" => "fog-secret", "FOG_API_URL" => fog, "OIDC_ISSUER" => issuer,
      "OIDC_CLIENT_ID" => "glass", "OIDC_CLIENT_SECRET" => "s3cret"))
  end

  def fog_answers(person:, integrations:)
    stub_request(:get, "#{fog}/app/v1/integrations").with(query: { person: person }, headers: { "Authorization" => "Bearer fog-secret" })
      .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: { integrations: integrations }.to_json)
  end

  it "lists them, asking fog as the person fog knows them to be" do
    admin.identities.create!(issuer: issuer, subject: "person:01J/01K")
    asked = fog_answers(person: "person:01J/01K", integrations: [
      { app: "think", title: "Think", role: "provider", installed: true, state: "connected" },
      { app: "immich", title: "Immich", role: "consumer", installed: true, state: "available", restarts: true, connectUrl: link },
      { app: "newtab", role: "consumer", installed: true, state: "available", problem: "glass is not running" }
    ])

    get "/api/v1/app_connections", headers: auth_headers(admin)

    expect(response).to have_http_status(:ok)
    expect(asked).to have_been_requested
    expect(json).to eq([
      { "app" => "think", "title" => "Think", "role" => "provider", "installed" => true, "state" => "connected",
        "incomplete" => false, "consent" => false, "restarts" => false, "problem" => nil, "connect_url" => nil },
      { "app" => "immich", "title" => "Immich", "role" => "consumer", "installed" => true, "state" => "available",
        "incomplete" => false, "consent" => false, "restarts" => true, "problem" => nil, "connect_url" => link },
      { "app" => "newtab", "title" => nil, "role" => "consumer", "installed" => true, "state" => "available",
        "incomplete" => false, "consent" => false, "restarts" => false, "problem" => "glass is not running", "connect_url" => nil }
    ])
  end

  it "answers anyone signed in, as nobody when fog didn't sign them in: fog decides who gets a link" do
    asked = fog_answers(person: "", integrations: [ { app: "immich", role: "consumer", installed: true, state: "available" } ])

    get "/api/v1/app_connections", headers: auth_headers(member)

    expect(response).to have_http_status(:ok)
    expect(asked).to have_been_requested
    expect(json.first["connect_url"]).to be_nil
  end

  it "is empty outside fog, and when fog can't say" do
    stub_request(:get, "#{fog}/app/v1/integrations").with(query: { person: "" }).to_return(status: 404)
    get "/api/v1/app_connections", headers: auth_headers(admin)
    expect(json).to eq([])

    stub_const("ENV", ENV.to_h.except("FOG_API_URL"))
    get "/api/v1/app_connections", headers: auth_headers(admin)
    expect(json).to eq([])
  end
end
