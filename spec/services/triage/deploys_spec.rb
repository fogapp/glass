# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Triage::Detectors::Deploys do
  let(:household) { create_household }
  let(:devop) { create_app(household: household, slug: "devop") }
  let(:now) { Time.now.utc.change(usec: 0) }
  let(:window) { Triage::Window.around(from: now - 2.hours, to: now) }

  def deploy(rev, status, at:, **attrs)
    Telemetry::Marker.insert!({ ts: at, app_id: devop.telemetry_id, kind: status == "failed" ? "incident" : "deploy",
                                title: "Deploy ##{rev} #{status}", release: nil, source: "fog",
                                attrs: { fog: "deploy", rev: rev, status: status }.merge(attrs) })
  end

  def found = Triage.scan(household, window: window, kind: Triage::Kind::Deploy)

  it "finds an app whose latest deploys failed, by the line they failed on" do
    deploy(40, "succeeded", at: now - 100.minutes)
    deploy(41, "failed", at: now - 60.minutes)
    deploy(42, "failed", at: now - 20.minutes, failure: "pure virtual method called", diagnosis: "The release command crashed")

    finding = found.sole
    expect(finding.subject).to have_attributes(app: "devop", name: "pure virtual method called")
    expect(finding.title).to eq("devop's deploy failed")
    expect(finding.summary).to eq("2 deploys in a row failed; the last #42 failed at #{(now - 20.minutes).iso8601} " \
                                  "on “pure virtual method called”. fog: The release command crashed.")
    expect(finding.signature.to_s).to eq("deploy: pure virtual method called")

    detail = Triage.detail(household, window: window, subject: finding.subject)
    expect(detail.facts.to_h { |fact| [ fact.label, fact.value ] }).to include("Revision" => "#42", "Failed in a row" => "2")
  end

  it "is gone once a deploy succeeds after it" do
    deploy(41, "failed", at: now - 60.minutes, failure: "pure virtual method called")
    deploy(42, "succeeded", at: now - 20.minutes)
    expect(found).to be_empty
  end
end
