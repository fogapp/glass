# typed: strict
# frozen_string_literal: true

module Fog
  # What an app's container printed that its own agent can't see: the
  # structured lines fog reads off Docker (`fog_app_log_lines`), kept as
  # `log` rows of that app with `src: "stdout"`. Thruster is the reason —
  # with X-Sendfile, Rails answers in 3 ms and never learns that the 15 MB
  # behind it took 28 s to leave; Thruster's request line does
  # (stream:docs/PLAYBACK_RESILIENCE.md › O1).
  #
  # Not every line: an app's agent already records each request it served,
  # so a request line is kept only when it says something the agent
  # couldn't — slow (SLOW_MS) or large (LARGE_BYTES), the transfers — and
  # any line above info is kept. Each app carries on from where the last
  # pass got to (`fog_state["stdout_since"]`), so nothing is read twice and
  # nothing is skipped while Glass is up; the first pass looks back fog's
  # two minutes.
  class Stdout
    extend T::Sig

    TOOL = "fog_app_log_lines"
    SLOW_MS = 1_000
    LARGE_BYTES = 1_048_576
    LIMIT = 2_000
    CURSOR = "stdout_since"

    class Result < T::Struct
      const :apps, Integer
      const :lines, Integer
      const :kept, Integer
      # Why the pass stopped early: a fog without the tool, or one not
      # answering. The next minute tries again from the same cursors.
      const :error, T.nilable(String)
    end

    sig { params(household: Household, client: McpClient, now: Time).returns(Result) }
    def self.call(household:, client:, now: Time.now.utc)
      apps = household.apps.where.not(fog_name: nil).to_a.select { |app| app.fog_state["state"] == "running" }
      lines = kept = 0
      apps.each do |app|
        seen, written = pull(app, client, now)
        lines += seen
        kept += written
      rescue UpstreamHttpClient::Error => e
        # One failure ends the pass rather than asking again for every app.
        return Result.new(apps: apps.size, lines: lines, kept: kept, error: e.message)
      end
      Result.new(apps: apps.size, lines: lines, kept: kept, error: nil)
    end

    # One app: its new lines since its cursor, the ones worth keeping
    # written, the cursor moved on.
    sig { params(app: App, client: McpClient, now: Time).returns([ Integer, Integer ]) }
    def self.pull(app, client, now)
      arguments = { "name" => app.fog_name, "limit" => LIMIT }
      since = app.fog_state[CURSOR]
      arguments["since"] = since if since.is_a?(String) && since.present?
      answer = client.call_tool(TOOL, arguments)
      lines = Array(answer["lines"]).grep(Hash)
      records = lines.filter_map { |line| record(line) }
      write(app, answer["container"].to_s, records, now) if records.any?
      advance(app, answer["next"])
      [ lines.size, records.size ]
    end
    private_class_method :pull

    # A line as a `log` record, or nil when it isn't worth a row.
    sig { params(line: T::Hash[String, T.untyped]).returns(T.nilable(T::Hash[String, T.untyped])) }
    def self.record(line)
      fields = line["fields"]
      return nil unless fields.is_a?(Hash)

      at = Time.iso8601(line["time"].to_s)
      level = level_of(fields["level"])
      request = fields["msg"] == "Request" && fields.key?("path")
      return nil unless level != "info" || (request && notable?(fields))

      { "t" => "log", "ts" => at.to_f, "lvl" => level, "src" => "stdout",
        "msg" => request ? request_words(fields) : fields["msg"].to_s.presence || "(no message)",
        "attrs" => fields.except("time", "level", "msg") }
    rescue ArgumentError
      nil
    end
    private_class_method :record

    sig { params(fields: T::Hash[String, T.untyped]).returns(T::Boolean) }
    def self.notable?(fields)
      fields["dur"].to_f >= SLOW_MS || fields["resp_content_length"].to_f >= LARGE_BYTES
    end
    private_class_method :notable?

    # Thruster's level words (INFO, WARN, ERROR) in Glass's.
    sig { params(raw: T.untyped).returns(String) }
    def self.level_of(raw)
      word = raw.to_s.downcase
      word = "warn" if word == "warning"
      Telemetry::LogLine::LEVELS.include?(word) ? word : "info"
    end
    private_class_method :level_of

    # "GET /media/s/…/seg-562.m4s 200: 15.2 MB in 27.6 s (4.4 Mb/s)".
    sig { params(fields: T::Hash[String, T.untyped]).returns(String) }
    def self.request_words(fields)
      words = "#{fields['method']} #{fields['path']} #{fields['status']}".squish
      bytes = fields["resp_content_length"].to_f
      seconds = fields["dur"].to_f / 1000
      sent = []
      sent << "#{(bytes / 1_000_000).round(1)} MB" if bytes.positive?
      sent << "in #{seconds.round(1)} s" if seconds.positive?
      sent << "(#{(bytes * 8 / seconds / 1_000_000).round(1)} Mb/s)" if bytes.positive? && seconds >= 0.05
      sent.any? ? "#{words}: #{sent.join(' ')}" : words
    end
    private_class_method :request_words

    # Through the ingest path, as the app's own lines would come: a batch
    # from a "stdout" process on the container's host. Not a heartbeat —
    # fog reading a container is not the app reporting.
    sig { params(app: App, container: String, records: T::Array[T::Hash[String, T.untyped]], now: Time).void }
    def self.write(app, container, records, now)
      header = { "v" => 1, "process" => { "kind" => "stdout", "host" => container[0, 12].presence || "fog", "pid" => 0,
                                          "runtime" => { "client" => "fog" } } }
      text = ([ header ] + records).map(&:to_json).join("\n")
      batch = Ingest::Batch.parse(app: app, text: text, now: now)
      Ingest::Writer.write!(app, batch, heartbeat: false)
    end
    private_class_method :write

    sig { params(app: App, after: T.untyped).void }
    def self.advance(app, after)
      return unless after.is_a?(String) && after.present? && after != app.fog_state[CURSOR]

      app.update_columns(fog_state: app.fog_state.merge(CURSOR => after)) # rubocop:disable Rails/SkipsModelValidations
    end
    private_class_method :advance
  end
end
