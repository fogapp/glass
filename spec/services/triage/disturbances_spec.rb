# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Triage::Detectors::Disturbances do
  let(:household) { create_household }
  let(:hook) { create_app(household: household, slug: "hook") }
  let(:hub) { create_app(household: household, slug: "hub") }
  let(:now) { Time.now.utc.change(usec: 0) }
  let(:window) { Triage::Window.around(from: now - 1.hour, to: now) }
  let(:lost) { %(PG::ConnectionBad: connection to server at "172.18.0.2", port 5432 failed: Connection refused) }

  before { allow(Devop::Remedies).to receive(:for).and_return({}) }

  # An outage as Fog::Outages marks it: where it began, and where it ended.
  def outage(id, from, to = nil, planned: false, reason: nil, errors: {})
    Telemetry::Partitions.ensure_for!([ "markers" ], from)
    base = { fog: "postgres", outage: id, planned: planned, reason: reason }.compact
    Telemetry::Marker.insert!({ ts: from, app_id: nil, kind: planned ? "event" : "incident", title: "Postgres unreachable", release: nil,
                                source: "fog", attrs: base.merge(state: "down") })
    return if to.nil?

    Telemetry::Marker.insert!({ ts: to, app_id: nil, kind: "event", title: "Postgres back", release: nil, source: "fog",
                                attrs: base.merge(state: "up", started_at: from.iso8601, errors: errors) })
  end

  def said(app, message, count:, from:, every: 10.seconds)
    write_batch(app, Array.new(count) { |index| wire_log(message, at: from + index * every, lvl: "error") })
  end

  def found(kind = Triage::Kind::Disturbance, **options) = Triage.scan(household, window: window, kind: kind, **options)

  describe "an outage like the others" do
    before do
      outage(7, now - 30.minutes, now - 27.minutes, errors: { "hook" => 40, "hub" => 12 })
      said(hook, lost, count: 6, from: now - 29.minutes)
      said(hub, lost, count: 6, from: now - 29.minutes)
      write_batch(hook, Array.new(4) do |index|
        wire_txn(at: now - 28.minutes + index, kind: "job", name: "SyncJob", status: "error", error: "ActiveRecord::ConnectionNotEstablished", http: nil)
      end)
    end

    it "takes each app's lost connection out of the list and says it once, as a notice" do
      expect(found(Triage::Kind::LogErrors)).to be_empty
      expect(found(Triage::Kind::Failing)).to be_empty
      expect(found(Triage::Kind::Shared)).to be_empty

      finding = found.sole
      expect(finding.subject).to have_attributes(app: nil, work: "postgres", name: "postgres@#{(now - 30.minutes).iso8601}")
      expect(finding.title).to eq("Postgres was unreachable for 3 min")
      expect(finding.severity).to eq(Triage::Severity::Notice)
      expect(finding.summary).to include("3 findings in hook, hub were this and are left out of the list.", "fog counted 52 errors against it.",
        "Like the ones before it.")
    end

    it "is on the page of an app it touched" do
      expect(found(app: "hub").map(&:title)).to eq([ "Postgres was unreachable for 3 min" ])
      expect(found(Triage::Kind::LogErrors, app: "hub")).to be_empty
    end

    it "says what it explains and what fog counted" do
      detail = Triage.detail(household, window: window, subject: found.sole.subject)
      explains = detail.evidence.find { |evidence| evidence.title == "What it explains" }
      expect(explains.rows.map { |row| [ row["app"], row["kind"] ] }).to contain_exactly([ "hook", "log errors" ], [ "hub", "log errors" ], [ "hook", "failing" ])
      expect(detail.evidence.find { |evidence| evidence.title == "What fog counted" }.rows.first).to eq("app" => "hook", "errors" => 40)
      expect(detail.facts.to_h { |fact| [ fact.label, fact.value ] }).to include("Planned" => "no", "Lasted" => "3 min")
      expect(detail.steps).to eq([ "Nothing to do: an outage like the ones before it, and every app recovered when it ended." ])
    end

    it "leaves an explained finding nothing to work up" do
      subject = Triage::Subject.new(kind: Triage::Kind::LogErrors, app: "hook", work: nil, name: lost)
      expect(Triage.find(household, window: window, subject: subject)).to be_nil
    end
  end

  it "keeps an app that went on failing after it, and says so" do
    outage(7, now - 30.minutes, now - 27.minutes)
    said(hook, lost, count: 6, from: now - 29.minutes)
    said(hub, lost, count: 6, from: now - 29.minutes)
    said(hub, lost, count: 6, from: now - 20.minutes, every: 1.minute)

    expect(found(Triage::Kind::LogErrors).map { |finding| finding.subject.app }).to eq([ "hub" ])
    finding = found.sole
    expect(finding.severity).to eq(Triage::Severity::Warning)
    expect(finding.summary).to include("Not like the others: hub still failing or quiet outside it.")
    detail = Triage.detail(household, window: window, subject: finding.subject)
    still = detail.evidence.find { |evidence| evidence.title == "Outside it as well" }
    expect(still.rows.sole).to include("app" => "hub", "inside" => 6.0, "outside" => 6.0)
  end

  it "never explains the server refusing, outage or not" do
    outage(7, now - 30.minutes, now - 27.minutes)
    said(hook, "ActiveRecord::ConnectionNotEstablished: FATAL: remaining connection slots are reserved", count: 6, from: now - 29.minutes)
    expect(found(Triage::Kind::LogErrors).map { |finding| finding.subject.app }).to eq([ "hook" ])
  end

  it "leaves an error it does not cause alone" do
    outage(7, now - 30.minutes, now - 27.minutes)
    said(hook, "Upstream answered 503", count: 6, from: now - 29.minutes)
    expect(found(Triage::Kind::LogErrors).map { |finding| finding.subject.app }).to eq([ "hook" ])
  end

  it "says nothing of a planned outage that explained nothing" do
    outage(7, now - 30.minutes, now - 29.minutes, planned: true, reason: "new setting")
    expect(found).to be_empty
  end

  it "titles a planned one by fog's reason" do
    outage(7, now - 30.minutes, now - 29.minutes, planned: true, reason: "new setting")
    said(hook, lost, count: 6, from: now - 30.minutes)
    expect(found.sole).to have_attributes(title: "fog took Postgres down for 1 min (new setting)", score: 5.0)
  end

  it "is loud when it lasts far longer than the ones before it" do
    [ 40, 30, 20 ].each_with_index { |days, index| outage(index + 1, now - days.days, now - days.days + 1.minute) }
    outage(7, now - 40.minutes, now - 25.minutes)
    said(hook, lost, count: 6, from: now - 39.minutes)

    finding = found.sole
    expect(finding.summary).to include("Not like the others: lasted 15 min, against a typical 1 min.")
    expect(finding.figures["typical_seconds"]).to eq(60)
    detail = Triage.detail(household, window: window, subject: finding.subject)
    expect(detail.evidence.find { |evidence| evidence.title == "The ones before it" }.rows.size).to eq(3)
  end

  it "is a pattern when it keeps happening" do
    [ 3, 2 ].each_with_index { |days, index| outage(index + 1, now - days.days, now - days.days + 1.minute) }
    outage(7, now - 30.minutes, now - 29.minutes)
    expect(found.sole.summary).to include("the 3rd unplanned outage in a week")
  end

  it "is critical while it lasts" do
    outage(7, now - 10.minutes)
    finding = found.sole
    expect(finding).to have_attributes(title: "Postgres is unreachable", severity: Triage::Severity::Critical)
  end

  describe "an app it silenced" do
    # A hub process heard from until `last`, and its replacement from
    # `back` on: hub was restarted in between.
    def restarted(last:, back:)
      write_batch(hub, [], pid: 1)
      write_batch(hub, [], pid: 2)
      processes = Telemetry::AgentProcess.where(app_id: hub.telemetry_id)
      processes.where(pid: 1).update_all(first_seen_at: now - 5.hours, last_seen_at: last)
      processes.where(pid: 2).update_all(first_seen_at: back, last_seen_at: now)
    end

    def quiet = found(Triage::Kind::Reporting)

    it "is the outage's when it went quiet in it and was heard again soon after" do
      outage(7, now - 30.minutes, now - 25.minutes)
      restarted(last: now - 30.minutes, back: now - 22.minutes)
      expect(quiet).to be_empty

      finding = found.sole
      expect(finding.severity).to eq(Triage::Severity::Notice)
      explains = Triage.detail(household, window: window, subject: finding.subject).evidence.find { |evidence| evidence.title == "What it explains" }
      expect(explains.rows.sole).to include("app" => "hub", "kind" => "reporting", "inside" => 1.0)
    end

    it "is the app's own when it went quiet before the outage" do
      outage(7, now - 30.minutes, now - 25.minutes)
      restarted(last: now - 40.minutes, back: now - 22.minutes)
      expect(quiet.map(&:title)).to eq([ "hub went quiet for 18 min" ])
    end

    it "is an outlier when the app did not come back soon after" do
      outage(7, now - 30.minutes, now - 25.minutes)
      restarted(last: now - 30.minutes, back: now - 5.minutes)
      expect(quiet.map(&:title)).to eq([ "hub went quiet for 25 min" ])
      expect(found.sole.summary).to include("Not like the others: hub still failing or quiet outside it.")
    end
  end
end
