# typed: strict
# frozen_string_literal: true

module Fog
  # The stretches the shared Postgres (fog-postgres) could not be reached,
  # as fog's watcher recorded them (fog's internal/pgwatch, read through
  # `fog_postgres_outages`), kept as fleet-wide markers: one where an outage
  # began, one where it ended. Triage reads them back as disturbances
  # (Triage::Disturbance): the apps' lost-connection errors inside one are
  # the outage's, not each app's.
  #
  # Glass keeps its own telemetry in that same Postgres, so it sees nothing
  # while an outage lasts and has to be told afterwards: fog keeps the
  # record, and each pass writes whatever of it is not marked yet. The end
  # is marked once fog has stopped counting errors against it (SETTLED), so
  # the counts it carries are the final ones.
  module Outages
    extend T::Sig

    TOOL = "fog_postgres_outages"
    # fog files errors under an outage until two minutes after it ends, and
    # holds one it is unsure of for 45 seconds more.
    SETTLED = T.let(3.minutes, ActiveSupport::Duration)
    # fog keeps far more than a pass needs; the last few cover any gap in
    # Glass's own syncing.
    LIMIT = 20

    class Result < T::Struct
      const :outages, Integer
      const :markers, Integer
      # Why the pass stopped: a fog without the tool, or one not answering.
      const :error, T.nilable(String)
    end

    sig { params(client: McpClient, now: Time).returns(Result) }
    def self.call(client:, now: Time.now.utc)
      outages = Array(client.call_tool(TOOL, { "limit" => LIMIT })["outages"]).grep(Hash)
      written = outages.sum { |outage| mark(outage, now) }
      Result.new(outages: outages.size, markers: written, error: nil)
    rescue UpstreamHttpClient::Error => e
      Result.new(outages: 0, markers: 0, error: e.message)
    end

    # The markers of one outage not written yet: its start, and its end
    # once settled.
    sig { params(outage: T::Hash[String, T.untyped], now: Time).returns(Integer) }
    def self.mark(outage, now)
      id = outage["id"]
      began = time(outage["startedAt"])
      return 0 unless id.is_a?(Integer) && began

      ended = time(outage["endedAt"])
      planned = outage["planned"] == true
      reason = outage["reason"].to_s.squish.presence&.first(200)
      base = { "fog" => "postgres", "outage" => id, "planned" => planned, "reason" => reason }.compact
      written = 0
      unless marked?(id, "down")
        title = planned ? "fog took Postgres down#{reason ? " (#{reason})" : ''}" : "Postgres unreachable"
        write(began, title, kind: planned ? "event" : "incident", attrs: base.merge("state" => "down"), now: now)
        written += 1
      end
      if ended && ended + SETTLED <= now && !marked?(id, "up")
        errors = outage["errors"].is_a?(Hash) ? outage["errors"].select { |app, count| app.is_a?(String) && count.is_a?(Integer) } : {}
        title = "Postgres back after #{Triage::Words.elapsed((ended - began) * 1000)}"
        write(ended, title, kind: "event", attrs: base.merge("state" => "up", "started_at" => began.iso8601, "errors" => errors), now: now)
        written += 1
      end
      written
    end
    private_class_method :mark

    sig { params(id: Integer, state: String).returns(T::Boolean) }
    def self.marked?(id, state)
      Telemetry::Marker.where(app_id: nil, source: "fog")
        .where("attrs->>'fog' = 'postgres' AND attrs->>'outage' = ? AND attrs->>'state' = ?", id.to_s, state).exists?
    end
    private_class_method :marked?

    sig { params(at: Time, title: String, kind: String, attrs: T::Hash[String, T.untyped], now: Time).void }
    def self.write(at, title, kind:, attrs:, now:)
      Telemetry::Partitions.ensure_for!([ "markers" ], at) if at < now - 86_400
      Telemetry::Marker.insert!({ ts: at, app_id: nil, kind: kind, title: title, release: nil, source: "fog", attrs: attrs }) # rubocop:disable Rails/SkipsModelValidations
    end
    private_class_method :write

    sig { params(value: T.untyped).returns(T.nilable(Time)) }
    def self.time(value)
      value.is_a?(String) && value.present? ? Time.iso8601(value).utc : nil
    rescue ArgumentError
      nil
    end
    private_class_method :time
  end
end
