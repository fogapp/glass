# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Triage::Detectors::Client do
  let(:household) { create_household }
  let(:hub) { create_app(household: household, slug: "hub") }
  let(:aio) { create_app(household: household, slug: "aio") }
  let(:now) { Time.now.utc.change(usec: 0) }
  let(:window) { Triage::Window.around(from: now - 1.hour, to: now) }
  let(:current) { ClientSource.digest("glass-ruby") }

  def process(app, pid:, digest:, client: "glass-ruby", last: now - 1.minute, runtime: nil)
    write_batch(app, [], pid: pid)
    runtime ||= { ruby: "3.4.2", client: client, agent: "0.1.0", agent_digest: digest }.compact
    Telemetry::AgentProcess.where(app_id: app.telemetry_id, pid: pid).update_all(runtime: runtime, last_seen_at: last)
  end

  def found = Triage.scan(household, window: window, kind: Triage::Kind::Client)

  it "works the digest out the way the gem does, from the copy this Glass carries" do
    expect(current).to match(/\A\h{16}\z/)
    expect(Glass.source_digest).to eq(current)
    expect(ClientSource.digest("glass-node")).to eq(ClientSource.of(Rails.root.join("clients/node/src").to_s))
    expect(ClientSource.digest("glass-go")).to be_nil
  end

  it "finds an app running an older copy, or one too old to say" do
    process(hub, pid: 1, digest: nil)
    process(hub, pid: 2, digest: "0123456789abcdef")
    process(aio, pid: 1, digest: current)

    finding = found.sole
    expect(finding.subject).to have_attributes(app: "hub", name: "glass-ruby")
    expect(finding.title).to eq("hub runs an older glass-ruby")
    expect(finding.summary).to include("2 of 2 processes", "reports 0123456789abcdef", "this Glass carries #{current}")
    expect(finding.severity).to eq(Triage::Severity::Notice)

    detail = Triage.detail(household, window: window, subject: finding.subject)
    expect(detail.steps.first).to eq("From a checkout of glass beside the app's: bin/sync-client ../hub")
    expect(detail.evidence.sole.rows.map { |row| row["digest"] }).to contain_exactly("none", "0123456789abcdef")
  end

  it "judges what an app ran last, not a process a deploy replaced" do
    process(hub, pid: 1, digest: "0123456789abcdef", last: now - 50.minutes)
    process(hub, pid: 2, digest: current)
    expect(found).to be_empty
  end

  it "knows a copy synced before the agent said which client it is" do
    process(hub, pid: 1, digest: nil, runtime: { ruby: "3.4.2", agent: "0.1.0", rails: "8.1.4.1", server: "puma" })
    process(aio, pid: 1, digest: nil, runtime: { node: "24.1.0", agent: "0.1.0" })
    expect(found.map { |finding| [ finding.subject.app, finding.subject.name ] })
      .to contain_exactly([ "hub", "glass-ruby" ], [ "aio", "glass-node" ])
  end

  it "leaves alone a sender that is not one of Glass's agents" do
    process(hub, pid: 1, digest: nil, runtime: { go: "go1.27.4", agent: "fog-go/1" })
    expect(found).to be_empty
  end

  it "leaves alone a client that does not say which copy it is" do
    process(hub, pid: 1, digest: nil, client: "glass-go")
    expect(found).to be_empty
  end
end
