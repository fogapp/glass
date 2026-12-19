# typed: strict
# frozen_string_literal: true

# Closes an incident once Devop has resolved the issue it keeps for it.
# Devop finds an alerting monitor in Triage (Detectors::Incidents) and keeps
# an issue for the finding, under the key both sides work out
# (Devop::TriageReport.key); its read-only token can change nothing here,
# so Glass asks. A monitor whose condition still holds alerts again on its
# next evaluation and opens a new incident. A no-op until Devop is connected
# on Glass's Integrations tab in fog.
class CloseResolvedIncidentsJob < ApplicationJob
  extend T::Sig
  include ManagedJob

  JOB_KEY = "close_resolved_incidents"
  DESCRIPTION = "Close the incidents whose issue Devop has resolved; a monitor still alerting opens a new one."

  queue_as :monitor
  limits_concurrency key: JOB_KEY, duration: 15.minutes

  sig { override.returns(T.nilable(String)) }
  def run_job
    client = Devop::Client.from_env
    return "Devop is not connected" if client.nil?

    open = Incident.unscoped.open.includes(:monitor).to_a
    closed = open.count { |incident| close_if_resolved(incident, client) }
    "#{open.size} open, #{closed} closed as resolved in Devop"
  end

  private

  sig { params(incident: Incident, client: Devop::Client).returns(T::Boolean) }
  def close_if_resolved(incident, client)
    monitor = T.must(incident.monitor)
    subject = Triage::Subject.new(kind: Triage::Kind::Incident, app: incident.app_slug, work: nil, name: monitor.id.to_s)
    issue = client.status(Devop::TriageReport.key(subject.id))&.dig("issue")
    return false unless issue.is_a?(Hash) && issue["state"] == "resolved"

    # An issue resolved before this incident opened was about an earlier one.
    resolved_at = Time.zone.parse(issue["resolved_at"].to_s)
    return false if resolved_at.nil? || resolved_at < incident.opened_at

    !Monitors::Close.call(monitor, reason: Incident::Reason::ResolvedInDevop, said: issue["url"].to_s.presence).nil?
  rescue UpstreamHttpClient::Error => e
    Activity.record(source: "monitors", event: "monitor.devop_unreadable", severity: Activity::Severity::Warn,
      summary: "Devop could not say whether #{monitor&.name}'s issue is resolved: #{e.message}")
    false
  end
end
