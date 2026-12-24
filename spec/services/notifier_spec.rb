# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Notifier do
  let(:household) { create_household }
  let(:rule) do
    household.monitors.create!(name: "slow", kind: "threshold", comparison: "gt", threshold: 100, window_seconds: 300, for_seconds: 0, notify: true,
      query: { "source" => "transactions", "filter" => "app:hook", "compute" => "p95(duration)" })
  end
  let(:incident) { Incident.create!(household_id: household.id, monitor: rule, opened_at: Time.now.utc, peak_value: 595.0, app_slug: "hook") }

  before { Current.household = household }

  def connect_horn
    stub_const("ENV", ENV.to_h.merge("HORN_URL" => "http://horn", "HORN_TOKEN" => "horn_spec", "GLASS_HOST" => "glass.example.test"))
  end

  it "sends what fog.yaml tells Horn it sends, and nothing else" do
    wants = YAML.load_file(Rails.root.join("fog.yaml")).dig("integrations", "wants")
    declared = wants.find { |want| want["offer"] == "horn/notify" }.fetch("signals")
    expect(declared.pluck("id")).to match_array(described_class::SIGNALS)
    expect(declared.pluck("urgency")).to all(be_in(%w[passive active time-sensitive critical]))
  end

  it "tells Horn an incident opened and that it is over, as one occurrence, and leaves ntfy alone" do
    connect_horn
    AppSetting.current.update!(ntfy_url: "http://ntfy")
    sent = []
    stub_request(:post, "http://horn/api/v1/notifications").with(headers: { "Authorization" => "Bearer horn_spec" })
      .to_return { |request| sent << [ request.headers["Idempotency-Key"], JSON.parse(request.body) ] && { status: 202, body: "{}" } }

    described_class.incident_opened(incident, rule, 595.0)
    described_class.incident_recovered(incident, rule)

    (opened_key, opened), (recovered_key, recovered) = sent
    expect(opened).to include("category" => "incident.opened", "title" => "Glass: slow", "collapse_key" => "incident-#{incident.id}",
      "url" => "https://glass.example.test/monitors/#{rule.id}", "labels" => { "monitor" => "slow", "app" => "hook" })
    expect(opened["body"]).to end_with("now 595.0")
    expect(opened).not_to include("to", "resolved", "urgency")
    expect(recovered).to include("category" => "incident.recovered", "title" => "Glass: slow recovered", "resolved" => true,
      "collapse_key" => opened["collapse_key"])
    expect([ opened_key, recovered_key ]).to eq([ "incident-#{incident.id}-incident.opened", "incident-#{incident.id}-incident.recovered" ])
    expect(a_request(:post, "http://ntfy/")).not_to have_been_made
  end

  it "falls back to ntfy when Horn doesn't take it, and says so in the system log" do
    connect_horn
    AppSetting.current.update!(ntfy_url: "http://ntfy", ntfy_topic: "glass")
    stub_request(:post, "http://horn/api/v1/notifications").to_return(status: 503)
    ntfy = stub_request(:post, "http://ntfy/").with(body: hash_including("title" => "Glass: slow")).to_return(status: 200, body: "{}")

    described_class.incident_opened(incident, rule, 595.0)

    expect(ntfy).to have_been_requested
    expect(ActivityEntry.where(event: "push.failed").pluck(:summary).sole).to start_with("Horn didn't take a notification")
  end

  it "pushes to ntfy alone when Horn isn't connected" do
    AppSetting.current.update!(ntfy_url: "http://ntfy", ntfy_topic: "glass")
    ntfy = stub_request(:post, "http://ntfy/").to_return(status: 200, body: "{}")

    described_class.incident_opened(incident, rule, 595.0)

    expect(ntfy).to have_been_requested
  end
end
