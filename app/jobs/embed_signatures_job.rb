# typed: strict
# frozen_string_literal: true

# Has think's embedding model place the signatures Triage sees (Triage::Kinship),
# so Detectors::Shared finds one problem said in other words in two apps. A
# no-op until think is connected on Glass's Integrations tab in fog and a
# model is chosen in Settings › Triage; Triage matches word for word until
# then, and for a signature this has not placed yet.
class EmbedSignaturesJob < ApplicationJob
  extend T::Sig
  include ManagedJob

  JOB_KEY = "embed_signatures"
  DESCRIPTION = "Have think's embedding model place the problems Triage found over the last day, so the same one said in other words is found in more than one app."

  # What one run reads: the list as it would read the last day.
  LOOKBACK = T.let(1.day, ActiveSupport::Duration)

  queue_as :default
  limits_concurrency key: JOB_KEY, duration: 15.minutes

  sig { override.returns(T.nilable(String)) }
  def run_job
    model = AppSetting.current.triage_embedding_model.presence
    return "no embedding model chosen (Settings › Triage)" if model.nil?

    client = ThinkClient.from_env
    return "think is not connected" if client.nil?

    household = Household.instance
    return "no household yet" if household.nil?

    now = Time.now.utc
    scan = Triage::Scan.new(household: household, window: Triage::Window.around(from: now - LOOKBACK, to: now))
    signatures = Triage::Detectors::Shared.signatures_in(scan)
    placed = Triage::Kinship.learn(household, signatures, client: client, model: model)
    "#{signatures.size} signatures seen, #{placed} placed by #{model}"
  rescue UpstreamHttpClient::Error => e
    Activity.record(source: "triage", event: "triage.embed_failed", severity: Activity::Severity::Warn, summary: "think could not place Triage's signatures: #{e.message}")
    "failed: #{e.message.truncate(120)}"
  end
end
