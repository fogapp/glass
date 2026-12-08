# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Triage::Detectors::Reporting do
  let(:household) { create_household }
  let(:stamp) { create_app(household: household, slug: "stamp") }
  let(:fog) { create_app(household: household, slug: "fog") }
  let(:now) { Time.now.utc.change(usec: 0) }
  let(:window) { Triage::Window.around(from: now - 2.hours, to: now) }

  # A process of stamp heard from between `first` and `last`, saying `lines`.
  def process(first:, last:, kind: "web", pid: 1, host: "a1", lines: [])
    write_batch(stamp, lines, kind: kind, host: host, pid: pid)
    Telemetry::AgentProcess.where(app_id: stamp.telemetry_id, kind: kind, host: host, pid: pid).update_all(first_seen_at: first, last_seen_at: last)
  end

  def fog_gauge(name, value, at:)
    wire_metric(name, at: at, tags: { app: "stamp", source: "fog" }, sum: value, min: value, max: value, last: value)
  end

  def reported(scope = window, **options) = Triage.scan(household, window: scope, kind: Triage::Kind::Reporting, **options)

  def detail_of(finding) = Triage.detail(household, window: window, subject: finding.subject)

  describe "an app that went quiet and came back" do
    let(:stopped_at) { now - 30.minutes }
    let(:back_at) { now - 24.minutes }

    before do
      goodbye = [ wire_log("Completed 200 OK in 14ms", at: stopped_at - 8), wire_log("SolidQueue-1.6.0 Shutdown Supervisor(fork) (164.8ms)", at: stopped_at - 1) ]
      process(first: now - 5.hours, last: stopped_at, lines: goodbye)
      process(first: now - 5.hours, last: stopped_at - 9, kind: "worker", host: "b2")
      process(first: back_at, last: now, pid: 7, host: "c3")
      process(first: back_at + 3, last: now, kind: "worker", pid: 7, host: "d4")
      write_batch(stamp, [ fog_gauge("fog.container.up", 1, at: stopped_at - 60), fog_gauge("fog.container.up", 0, at: stopped_at + 120),
        fog_gauge("fog.container.memory_bytes", 950, at: stopped_at - 60), fog_gauge("fog.container.memory_limit_bytes", 1000, at: stopped_at - 60) ],
        pid: 7, host: "c3")
      Telemetry::Marker.insert!({ ts: stopped_at - 80, app_id: fog.telemetry_id, kind: "deploy", title: "Deployed v0.14.59", release: "v0.14.59", source: "agent", attrs: {} })
    end

    it "is one finding that says how long, and survives the app being back" do
      finding = reported.sole
      expect(finding.subject).to have_attributes(app: "stamp", work: nil, name: "outage")
      expect(finding.title).to eq("stamp went quiet for 6 min")
      expect(finding.figures).to include("count" => 1, "seconds" => 360)
      expect(finding.severity).to eq(Triage::Severity::Notice)
      expect(reported(Triage::Window.around(from: now - 10.minutes, to: now))).to be_empty
    end

    it "says how it ended, what fog saw, and what happened just before" do
      detail = detail_of(reported.sole)
      expect(detail.description).to include(
        "2 processes on 2 hosts last reported at #{stopped_at.iso8601}, all within 9 s of each other",
        "nothing reported for 6 min", "clean shutdown", "Fog saw its container down", "95% of its memory limit",
        "1.3 min before the last report: “fog: Deployed v0.14.59”"
      )
      expect(detail.facts.to_h { |fact| [ fact.label, fact.value ] }).to include(
        "How it ended" => "a clean shutdown — it was told to stop", "Fog saw" => "the container down", "Back at" => back_at.iso8601
      )
      lines, markers = detail.evidence.values_at(0, 1)
      expect(lines.rows.first["message"]).to start_with("SolidQueue-1.6.0 Shutdown Supervisor")
      expect(markers.rows).to include(a_hash_including("kind" => "deploy", "title" => "fog: Deployed v0.14.59"))
      up = detail.evidence.find { |evidence| evidence.title == "What fog saw of the container" }
      expect(up.query).to include("source" => "metrics", "metric" => "fog.container.up", "filter" => "app:stamp", "from" => (stopped_at - 30.minutes).to_f)
      expect(detail.steps.first).to start_with("Something asked it to stop")
      expect(Triage::Brief.render(detail, window: window)).to include("### The last lines before it went quiet", "### The processes that went quiet")
    end
  end

  describe "an app that is quiet now" do
    it "blames the agent when fog says the container never stopped" do
      process(first: now - 5.hours, last: now - 10.minutes, lines: [ wire_log("Completed 200 OK in 14ms", at: now - 10.minutes - 2) ])
      write_batch(create_app(household: household, slug: "hub"), [])
      Ingest::Receiver.call(key: ingest_key_for(stamp, name: "fog").record,
        text: batch_body([ fog_gauge("fog.container.up", 1, at: now - 5.minutes), fog_gauge("fog.container.up", 1, at: now - 2.minutes) ], kind: "fog", host: "fog"))
      Telemetry::AgentProcess.where(app_id: stamp.telemetry_id, kind: "fog").delete_all

      finding = reported.sole
      expect(finding).to have_attributes(title: "stamp stopped reporting", severity: Triage::Severity::Critical)
      expect(finding.summary).to include("1 process reported until #{(now - 10.minutes).iso8601}", "nothing has for 10 min")
      detail = detail_of(finding)
      expect(detail.description).to include("with no shutdown logged", "it is its agent that stopped reaching Glass")
      expect(detail.steps.first).to include("ingest key")
      expect(detail.steps.last).to eq("Done when stamp reports again (Fleet shows it live).")
    end

    it "names the kind of process when only that kind is, and admits what it cannot know" do
      process(first: now - 5.hours, last: now)
      process(first: now - 5.hours, last: now - 20.minutes, kind: "worker", host: "b2")
      finding = reported.sole
      expect(finding.subject).to have_attributes(work: "worker", name: "stopped")
      expect(finding.title).to eq("stamp's worker processes stopped reporting")
      detail = detail_of(finding)
      expect(detail.description).to include("ships no log lines for that moment", "Fog has no reading")
      expect(detail.filter).to eq("app:stamp process:worker")
    end
  end

  it "does not take a task that ran and finished, or a deploy's handover, for an outage" do
    process(first: now - 90.minutes, last: now - 85.minutes, kind: "task", host: "t0")
    process(first: now - 5.hours, last: now - 40.minutes)
    process(first: now - 40.minutes - 50.seconds, last: now, pid: 2)
    expect(reported).to be_empty
  end
end

RSpec.describe Triage::Silence do
  def heard(first, last) = Telemetry::AgentProcess.new(first_seen_at: first, last_seen_at: last)

  it "finds each stretch nothing reported, and the one still going" do
    now = Time.now.utc
    silences = described_class.among([
      heard(now - 9.hours, now - 6.hours), heard(now - 8.hours, now - 6.hours - 20.seconds), heard(now - 7.hours, now - 6.hours - 10.minutes),
      heard(now - 5.hours, now - 1.hour)
    ])
    expect(silences.map(&:over?)).to eq([ true, false ])
    expect(silences.first).to have_attributes(from: be_within(1).of(now - 6.hours), to: be_within(1).of(now - 5.hours), spread: be_within(1).of(20))
    expect(silences.first.processes.size).to eq(2)
    expect(silences.first.seconds).to be_within(1).of(3600)
    expect(described_class.among([ heard(now - 1.hour, now) ])).to be_empty
  end
end
