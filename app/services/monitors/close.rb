# typed: strict
# frozen_string_literal: true

module Monitors
  # Closing a monitor's open incident for a reason other than its condition
  # passing (Evaluator closes those): the monitor was turned off, or Devop
  # resolved the issue it kept for it. Either way the monitor no longer
  # says "alert": a disabled one is no data, nothing evaluates it; an
  # enabled one starts again from ok, so the next evaluation that finds the
  # condition holding opens a new incident — a fix that didn't hold is seen.
  module Close
    extend T::Sig

    sig { params(monitor: MonitorRule, reason: Incident::Reason, now: Time, said: T.nilable(String)).returns(T.nilable(Incident)) }
    def self.call(monitor, reason:, now: Time.now.utc, said: nil)
      incident = monitor.open_incident
      return nil if incident.nil?

      state = monitor.enabled ? MonitorRule::State::Ok : MonitorRule::State::NoData
      MonitorRule.transaction do
        incident.update!(closed_at: now, closed_reason: reason.serialize)
        monitor.update!(state: state.serialize, state_since: now, pending_since: nil)
      end
      words = reason == Incident::Reason::MonitorDisabled ? "turned off" : "resolved in Devop"
      Activity.record(source: "monitors", event: "monitor.closed", summary: [ "#{monitor.name}: incident closed, #{words}", said ].compact.join(" — "),
        subject: monitor, household_id: monitor.household_id)
      FogEvents.incident_closed(incident, monitor)
      incident
    end
  end
end
