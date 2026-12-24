# typed: strict
# frozen_string_literal: true

# Tells people about an incident: through Horn when fog connected it
# (HornClient), which decides who hears and how, and otherwise through
# whatever Settings › Notifications has (ntfy). Horn that didn't take it
# falls back to ntfy, so an alert is not lost to the router being away. A
# push is a nicety on top of the durable incident row, so a failure is
# recorded and swallowed.
module Notifier
  extend T::Sig

  # What Glass sends Horn, by the ids fog.yaml declares under its want of
  # `horn/notify` (`signals`): the household picks in Horn what happens for
  # each. spec/services/notifier_spec.rb holds the two lists together.
  OPENED = "incident.opened"
  RECOVERED = "incident.recovered"
  SIGNALS = T.let([ OPENED, RECOVERED ].freeze, T::Array[String])

  sig { params(incident: Incident, monitor: MonitorRule, value: T.nilable(Float)).void }
  def self.incident_opened(incident, monitor, value)
    push(OPENED, incident, monitor, title: "Glass: #{monitor.name}",
      message: "#{monitor.condition_text} — now #{value&.round(3) || 'no data'}")
  end

  sig { params(incident: T.nilable(Incident), monitor: MonitorRule).void }
  def self.incident_recovered(incident, monitor)
    push(RECOVERED, incident, monitor, title: "Glass: #{monitor.name} recovered", message: monitor.condition_text)
  end

  sig { params(signal: String, incident: T.nilable(Incident), monitor: MonitorRule, title: String, message: String).void }
  def self.push(signal, incident, monitor, title:, message:)
    return if horn(signal, incident, monitor, title: title, message: message)

    client = NtfyClient.for(AppSetting.cached)
    return if client.nil?

    client.publish(title: title, message: message)
  rescue UpstreamHttpClient::Error => e
    Activity.record(source: "notifications", event: "push.failed", severity: Activity::Severity::Warn,
      summary: "ntfy push failed: #{e.message}", exception: e)
  end
  private_class_method :push

  # Whether Horn took it. Opened and recovered share a collapse key, so the
  # news that it is over takes the place of the alert where Horn showed it.
  sig { params(signal: String, incident: T.nilable(Incident), monitor: MonitorRule, title: String, message: String).returns(T::Boolean) }
  def self.horn(signal, incident, monitor, title:, message:)
    client = HornClient.from_env
    return false if client.nil?

    # An incident names the occurrence; a recovery with none to close is
    # named by its monitor and the minute.
    occurrence = incident ? "incident-#{incident.id}" : "monitor-#{monitor.id}-#{Time.now.utc.strftime('%Y%m%dT%H%M')}"
    origin = GlassHost.origin
    client.notify({
      "title" => title.truncate(200), "body" => message.truncate(500), "category" => signal,
      "url" => origin && "#{origin}/monitors/#{monitor.id}", "collapse_key" => occurrence,
      "resolved" => signal == RECOVERED ? true : nil,
      "labels" => { "monitor" => monitor.name, "app" => incident&.app_slug }.compact
    }.compact, idempotency_key: "#{occurrence}-#{signal}")
    true
  rescue UpstreamHttpClient::Error => e
    Activity.record(source: "notifications", event: "push.failed", severity: Activity::Severity::Warn,
      summary: "Horn didn't take a notification: #{e.message}", exception: e)
    false
  end
  private_class_method :horn
end
