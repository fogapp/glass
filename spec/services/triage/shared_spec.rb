# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Triage::Detectors::Shared do
  let(:household) { create_household }
  let(:hook) { create_app(household: household, slug: "hook") }
  let(:hub) { create_app(household: household, slug: "hub") }
  let(:stream) { create_app(household: household, slug: "stream") }
  let(:now) { Time.now.utc.change(usec: 0) }
  let(:window) { Triage::Window.around(from: now - 1.hour, to: now) }

  def shared(scope = window, **options) = Triage.scan(household, window: scope, kind: Triage::Kind::Shared, **options)

  # `count` error lines over the hour before `ending`: the same message
  # each time, with this app's own number in it (LogErrors counts a message
  # as it was said).
  def errors(app, message, count: 8, ending: now)
    said = format(message, app.slug.sum)
    write_batch(app, Array.new(count) { |index| wire_log(said, at: ending - (index + 1) * (50.minutes / count), lvl: "error") })
  end

  def runtime(app, **values)
    Telemetry::AgentProcess.where(app_id: app.telemetry_id).update_all(runtime: { ruby: "3.4.2", client: "glass-ruby" }.merge(values))
  end

  before { allow(Devop::Remedies).to receive(:for).and_return({}) }

  describe "the same error line in two apps" do
    before do
      errors(hook, "Upstream answered 503 for order %d")
      errors(hub, "Upstream answered 503 for order %d")
      errors(stream, "Something else entirely %d")
    end

    it "is one finding about both, named by the line with their details taken out" do
      finding = shared.sole
      expect(finding.subject).to have_attributes(app: nil, name: "log: Upstream answered # for order #")
      expect(finding.title).to eq("hook and hub log “Upstream answered # for order #”")
      expect(finding.summary).to start_with("The same error line in 2 apps: hook and hub.")
      expect(finding.figures["apps"]).to eq(%w[hook hub])
      expect(finding.signature.key).to match(/\Asig:\h{32}\z/)
      # Its own findings stand beside it.
      expect(Triage.scan(household, window: window, kind: Triage::Kind::LogErrors).map { |f| f.subject.app }).to contain_exactly("hook", "hub", "stream")
    end

    it "is listed on either app's page, and not on an app without it" do
      expect(shared(app: "hub").map(&:title)).to eq([ "hook and hub log “Upstream answered # for order #”" ])
      expect(shared(app: "stream")).to be_empty
    end

    it "says when each began and what the apps have in common, and what else shares it" do
      write_batch(stream, [ wire_log("fine", at: now - 5.minutes) ])
      runtime(hook, rails: "8.1.3", agent_digest: "aaaa")
      runtime(hub, rails: "8.1.3", agent_digest: "aaaa")
      runtime(stream, rails: "8.1.3", agent_digest: "bbbb")
      detail = Triage.detail(household, window: window, subject: shared.sole.subject)

      where = detail.evidence.find { |evidence| evidence.title == "Where it is" }
      expect(where.rows.map { |row| row["app"] }).to contain_exactly("hook", "hub")
      expect(where.rows.map { |row| row["kind"] }.uniq).to eq([ "log errors" ])
      expect(detail.facts.to_h { |fact| [ fact.label, fact.value ] }).to include("Apps" => "hook, hub", "Began" => start_with("together"))

      factors = detail.evidence.find { |evidence| evidence.title == "What the apps have in common" }.rows.to_h { |row| [ row["factor"], row ] }
      expect(factors["agent_digest"]).to include("value" => "aaaa", "also" => "none")
      expect(factors["rails"]).to include("value" => "8.1.3", "also" => "stream")
      expect(detail.description).to include("began together")
      expect(detail.steps.last).to eq("Done when none of hook and hub says it.")
      expect(Triage::Brief.render(detail, window: window)).to include("# hook and hub log")
    end
  end

  it "matches what think's embedding model placed together, said in other words" do
    errors(hook, "Connection refused - connect(2) for 10.0.0.%d")
    errors(hub, "connect ECONNREFUSED 10.0.0.%d")
    expect(shared).to be_empty

    AppSetting.current.update!(triage_embedding_model: "embed")
    head = "log: Connection refused - connect(#) for <ip>"
    TriageSignature.create!(household: household, label: head, family: "log", model: "embed", cluster: head, seen_at: now)
    TriageSignature.create!(household: household, label: "log: connect ECONNREFUSED <ip>", family: "log", model: "embed", cluster: head, seen_at: now)
    # Placed by another model, it says nothing about this one.
    TriageSignature.create!(household: household, label: "log: Something", family: "log", model: "old", cluster: head, seen_at: now)

    finding = shared.sole
    expect(finding.subject.name).to eq(head)
    expect(finding.figures["apps"]).to eq(%w[hook hub])
  end

  it "says where it stopped: an app that said it before and not since" do
    errors(hook, "Upstream answered 503 for order %d")
    errors(hub, "Upstream answered 503 for order %d", ending: now - 12.hours)

    finding = shared.sole
    expect(finding.title).to eq("hook logs “Upstream answered # for order #” — fixed in hub")
    expect(finding.summary).to include("hook still has it.", "It stopped in hub: said it 8 times in the 24 hours before, and not since.")
    expect(finding.figures["stopped_in"]).to eq([ "hub" ])
  end

  it "says what Devop already fixed in another app" do
    errors(hook, "Upstream answered 503 for order %d")
    key = Triage::Signature.of(Triage::Signature::Family::Log, "Upstream answered 503 for order 1").key
    remedy = { "signature" => key, "app" => "devop", "title" => "devop · Upstream answered 503", "issue_url" => "https://devop.test/issues/1",
               "state" => "resolved", "resolved_at" => "2026-12-06T20:00:00Z",
               "fix" => { "title" => "Retry the upstream once", "pull_number" => 12, "pull_url" => "https://gitea.test/devop/pulls/12",
                          "merged_at" => "2026-12-06T19:48:11Z", "outcome" => "confirmed" } }
    allow(Devop::Remedies).to receive(:for).and_return({ key => [ remedy ] })

    finding = shared.sole
    expect(finding.title).to eq("hook logs “Upstream answered # for order #” — fixed in devop")
    expect(finding.summary).to include("Devop fixed it in devop — “Retry the upstream once”, merged 2026-12-06.")
    detail = Triage.detail(household, window: window, subject: finding.subject)
    fixes = detail.evidence.find { |evidence| evidence.title == "What Devop fixed elsewhere" }
    expect(fixes.rows.sole).to include("app" => "devop", "pull" => "https://gitea.test/devop/pulls/12")
    expect(detail.steps.first).to include("https://gitea.test/devop/pulls/12", "make the same change in hook")
  end

  it "leaves alone a fix Devop made in an app that still has it" do
    errors(hook, "Upstream answered 503 for order %d")
    key = Triage::Signature.of(Triage::Signature::Family::Log, "Upstream answered 503 for order 1").key
    allow(Devop::Remedies).to receive(:for).and_return({ key => [ { "signature" => key, "app" => "hook", "issue_url" => "x" } ] })
    expect(shared).to be_empty
  end

  describe "requests failing in two apps" do
    def failing(app, name, error)
      write_batch(app, Array.new(8) { |index| wire_txn(at: now - (index + 1) * 5.minutes, name: name, status: "error", http: 502, error: error) })
    end

    it "is one problem when both fail with the same error" do
      failing(hook, "OrdersController#create", "Faraday::TimeoutError")
      failing(hub, "ItemsController#index", "Faraday::TimeoutError")
      expect(shared.sole.subject.name).to eq("error: Faraday::TimeoutError")
    end

    it "is none when each only answered 5xx: the status the Go client names is the endpoint's own" do
      failing(hook, "GET /app/v1/search/{app}", "http 502")
      failing(hub, "/v1/", "http 502")
      expect(shared).to be_empty
      expect(Triage.scan(household, window: window, kind: Triage::Kind::Failing).map { |finding| finding.subject.app }).to contain_exactly("hook", "hub")
    end
  end

  describe "deploys that failed on the same line" do
    def deploy(app, rev, status, at:, failure: nil)
      attrs = { fog: "deploy", rev: rev, status: status, failure: failure }.compact
      Telemetry::Marker.insert!({ ts: at, app_id: app.telemetry_id, kind: status == "failed" ? "incident" : "deploy",
                                  title: "Deploy ##{rev} #{status}", release: nil, source: "fog", attrs: attrs })
    end

    it "is one finding, and one deployed past is where it was fixed" do
      deploy(hook, 7, "failed", at: now - 20.minutes, failure: "pure virtual method called")
      deploy(hub, 3, "failed", at: now - 10.minutes, failure: "pure virtual method called")
      deploy(stream, 9, "failed", at: now - 6.hours, failure: "pure virtual method called")
      deploy(stream, 10, "succeeded", at: now - 5.hours)

      finding = shared.sole
      expect(finding.subject.name).to eq("deploy: pure virtual method called")
      expect(finding.title).to eq("hook and hub failed to deploy on “pure virtual method called”")
      expect(finding.figures["stopped_in"]).to eq([ "stream" ])
      expect(finding.summary).to include("It stopped in stream: deploy #9 failed on it")
    end
  end
end
