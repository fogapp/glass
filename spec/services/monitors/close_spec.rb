# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Closing an incident its monitor won't" do
  let(:household) { create_household }
  let(:hook) { create_app(household: household, slug: "hook") }
  let(:now) { Time.now.utc }

  def alerting
    write_batch(hook, [ wire_txn(at: now - 60, dur: 500) ])
    rule = household.monitors.create!(name: "slow", kind: "threshold", query: { "source" => "transactions", "filter" => "app:hook", "compute" => "p95(duration)" },
      comparison: "gt", threshold: 100, window_seconds: 300, for_seconds: 0, notify: false)
    Monitors::Evaluator.call(rule, now: now)
    expect(rule.reload.state).to eq("alert")
    rule
  end

  before { Current.household = household }

  it "says why one closed when its monitor recovered" do
    rule = alerting
    incident = rule.open_incident
    Monitors::Evaluator.call(rule, now: now + 1.hour)
    expect(incident.reload).to have_attributes(closed_reason: "recovered", closed_at: be_present)
  end

  it "closes the incident of a monitor turned off, which nothing evaluates any more" do
    rule = alerting
    incident = rule.open_incident
    rule.update!(enabled: false)
    expect(incident.reload).to have_attributes(closed_reason: "monitor_disabled", closed_at: be_present)
    expect(rule.reload).to have_attributes(state: "no_data", open_incident: nil)
  end

  describe CloseResolvedIncidentsJob do
    around do |example|
      previous = ENV.to_h.slice("DEVOP_URL", "DEVOP_TOKEN")
      ENV.update("DEVOP_URL" => "http://devop", "DEVOP_TOKEN" => "devop_spec")
      example.run
    ensure
      %w[DEVOP_URL DEVOP_TOKEN].each { |name| previous.key?(name) ? ENV[name] = previous[name] : ENV.delete(name) }
    end

    def devop_says(rule, state:, resolved_at: nil)
      subject = Triage::Subject.new(kind: Triage::Kind::Incident, app: "hook", work: nil, name: rule.id.to_s)
      stub_request(:get, "http://devop/api/v1/submissions/#{Devop::TriageReport.key(subject.id)}")
        .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: {
          key: Devop::TriageReport.key(subject.id), state: "watched",
          issue: { id: 7, url: "https://devop.example/issues/7", state: state, resolved_at: resolved_at&.iso8601 }
        }.to_json)
    end

    it "closes one whose issue Devop resolved, and the monitor alerts again if it still holds" do
      rule = alerting
      incident = rule.open_incident
      devop_says(rule, state: "open")
      expect(described_class.new.run_job).to eq("1 open, 0 closed as resolved in Devop")
      expect(incident.reload.closed_at).to be_nil

      devop_says(rule, state: "resolved", resolved_at: now + 60)
      expect(described_class.new.run_job).to eq("1 open, 1 closed as resolved in Devop")
      expect(incident.reload).to have_attributes(closed_reason: "resolved_in_devop", closed_at: be_present)
      expect(rule.reload).to have_attributes(state: "ok", enabled: true)

      Monitors::Evaluator.call(rule, now: now + 120)
      expect(rule.reload.state).to eq("alert")
      expect(rule.open_incident).to have_attributes(closed_at: nil)
      expect(rule.open_incident.id).not_to eq(incident.id)
    end

    it "leaves one alone that Devop resolved before it opened, or never heard of" do
      rule = alerting
      devop_says(rule, state: "resolved", resolved_at: now - 1.day)
      expect(described_class.new.run_job).to eq("1 open, 0 closed as resolved in Devop")

      stub_request(:get, %r{http://devop/api/v1/submissions/}).to_return(status: 404, body: "{}")
      expect(described_class.new.run_job).to eq("1 open, 0 closed as resolved in Devop")
      expect(rule.reload.open_incident).to be_present
    end

    it "does nothing until Devop is connected" do
      ENV.delete("DEVOP_URL")
      expect(described_class.new.run_job).to eq("Devop is not connected")
    end
  end
end
