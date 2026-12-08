# typed: strict
# frozen_string_literal: true

module Devop
  # Everything Glass has around one error-level log line, as the submission
  # Devop takes (devop's docs/submissions.md): the line, the request or job
  # that wrote it, what was logged around it, and how often it has been said.
  # Each reading is the read path's (Query::Runner through the asker's
  # Query::Context), so a report holds nothing the person sending it could
  # not have read in the console.
  #
  # The key is the message's, not the line's: the same message handed over
  # again is the same problem to Devop, refreshed.
  class LogReport
    extend T::Sig

    Row = T.type_alias { T::Hash[String, T.untyped] }

    LEVELS = T.let(%w[error fatal].freeze, T::Array[String])
    # Devop keeps 20,000 characters of details; the sections are budgeted so
    # the line itself is never what gets cut.
    DETAILS_LIMIT = 20_000
    MESSAGE_LIMIT = 4_000
    LINE_LIMIT = 500
    AROUND_LINES = 60
    # What was logged by the same process shortly before the line, and just after.
    BEFORE = T.let(30.seconds, ActiveSupport::Duration)
    AFTER = T.let(5.seconds, ActiveSupport::Duration)
    # How far either side of the line its trace is looked for.
    TRACE_REACH = T.let(1.hour, ActiveSupport::Duration)
    HISTORY = T.let(1.day, ActiveSupport::Duration)

    sig { params(app: String, message: String).returns(String) }
    def self.key(app, message) = "log:#{app}:#{Digest::SHA256.hexdigest(message).first(16)}"

    # A line's message as eight hex digits (FNV-1a over its UTF-16 code
    # units): what tells apart lines one app wrote in the same microsecond.
    # The console computes the same (lib/logLine.ts `lineMark`), and the two
    # are pinned to the same vectors by spec.
    sig { params(message: String).returns(String) }
    def self.mark(message)
      units = T.cast(message.encode("UTF-16LE", invalid: :replace, undef: :replace).unpack("v*"), T::Array[Integer])
      format("%08x", units.reduce(0x811c9dc5) { |hash, unit| ((hash ^ unit) * 0x01000193) & 0xffffffff })
    end

    sig { params(line: Row).returns(T::Boolean) }
    def self.error?(line) = LEVELS.include?(line["level"].to_s)

    sig { params(context: Query::Context, line: Row).void }
    def initialize(context, line)
      @context = context
      @line = line
      @app = T.let(line["app"].to_s, String)
      @message = T.let(line["message"].to_s, String)
      @at = T.let(Time.at(line["ts"].to_f).utc, Time)
    end

    sig { returns(String) }
    def key = self.class.key(@app, @message)

    # The body of `PUT /api/v1/submissions/:key`.
    sig { returns(T::Hash[Symbol, T.untyped]) }
    def body
      count = occurrences
      {
        title: "#{@app} · #{Triage::Words.clip(@message, 160)}",
        summary: "Logged at #{@line['level']} level by #{@app}#{count ? ", #{Triage::Words.count(count)} times in the last day" : ''}. Handed over from Glass's logs.",
        details: details.first(DETAILS_LIMIT),
        severity: @line["level"] == "fatal" ? "critical" : "warning",
        app: @app,
        link: link,
        facts: facts(count),
        # The message with this app's details taken out: Devop tells Glass
        # what it fixed under it (Devop::Remedies), and Triage finds it in
        # another app.
        signature: Triage::Signature.of(Triage::Signature::Family::Log, @message)&.key
      }.compact
    end

    private

    sig { params(count: T.nilable(Float)).returns(T::Array[T::Hash[Symbol, String]]) }
    def facts(count)
      [
        [ "Level", @line["level"] ], [ "Logged at", @at.iso8601(3) ], [ "Source", @line["source"] ], [ "Process", process_text ],
        [ "Release", @line["release"] ], [ "Trace", @line["trace"] ], [ "Occurrences, last day", count && Triage::Words.count(count) ]
      ].filter_map { |label, value| value.to_s.presence && { label: label, value: value.to_s.truncate(250) } }
    end

    sig { returns(String) }
    def details
      [ section("The line", line_text), section("Its attributes", attributes_text), section("The request or job that wrote it", work_text),
        section(around_title, around_text), section("How often, by release, in the last day", releases_text) ].compact.join("\n\n")
    end

    sig { params(title: String, text: T.nilable(String)).returns(T.nilable(String)) }
    def section(title, text) = text.presence && "## #{title}\n\n#{text}"

    sig { returns(String) }
    def line_text
      [ "#{@at.iso8601(6)} #{@line['level'].to_s.upcase} #{@app} (#{process_text}, source #{@line['source']}, release #{@line['release'] || 'unknown'})",
        @message.truncate(MESSAGE_LIMIT) ].join("\n")
    end

    sig { returns(String) }
    def process_text = [ @line["process"], @line["host"] ].compact_blank.join(" @ ")

    sig { returns(T.nilable(String)) }
    def attributes_text
      attrs = @line["attrs"]
      return nil unless attrs.is_a?(Hash) && attrs.any?

      attrs.map { |name, value| "#{name}: #{(value.is_a?(String) ? value : value.to_json).truncate(LINE_LIMIT)}" }.join("\n")
    end

    # The unit of work the line was written under, when it was traced.
    sig { returns(T.nilable(String)) }
    def work_text
      trace = @line["trace"].to_s.presence
      return nil if trace.nil?

      rows = list("transactions", "trace:#{trace}", from: @at - TRACE_REACH, to: @at + TRACE_REACH, limit: 5)
      return "Trace #{trace} — Glass kept no request or job for it." if rows.empty?

      rows.map do |row|
        [ "#{row['app']} #{row['kind']} #{row['name']}", row["method"] && "#{row['method']} #{row['path']}".strip,
          row["http_status"] && "HTTP #{row['http_status']}", "status #{row['status']}", Triage::Words.ms(row["duration"]),
          row["error"].to_s.presence && "error: #{row['error'].to_s.truncate(LINE_LIMIT)}", "trace #{trace}" ].compact.join(" · ")
      end.join("\n")
    end

    sig { returns(T::Boolean) }
    def traced? = @line["trace"].to_s.present?

    sig { returns(String) }
    def around_title
      traced? ? "Everything logged under the same trace" : "What the same process logged in the #{BEFORE.to_i} seconds before, and the #{AFTER.to_i} after"
    end

    # Oldest first, as a log reads; the line itself is marked.
    sig { returns(T.nilable(String)) }
    def around_text
      rows =
        if traced?
          list("logs", "trace:#{@line['trace']}", from: @at - TRACE_REACH, to: @at + TRACE_REACH, limit: AROUND_LINES)
        else
          list("logs", [ Query::Filter.pair("app", @app), Query::Filter.quote("process", @line["process"]) ].join(" "),
            from: @at - BEFORE, to: @at + AFTER, limit: AROUND_LINES)
        end
      return nil if rows.size < 2

      rows.reverse.map do |row|
        mark = row["ts"] == @line["ts"] && row["message"] == @message ? ">" : " "
        "#{mark} #{Time.at(row['ts'].to_f).utc.iso8601(3)} #{row['level'].to_s.upcase.ljust(5)} #{row['message'].to_s.squish.truncate(LINE_LIMIT)}"
      end.join("\n")
    end

    sig { returns(T.nilable(String)) }
    def releases_text
      rows = table(group_by: %w[release])
      return nil if rows.empty?

      rows.map { |row| "#{row['release'] || 'unknown release'}: #{Triage::Words.count(row['count'])}" }.join("\n")
    end

    # nil when it cannot be counted: the report is still worth sending.
    sig { returns(T.nilable(Float)) }
    def occurrences = table(group_by: []).first&.fetch("count", nil)&.to_f

    sig { params(group_by: T::Array[String]).returns(T::Array[Row]) }
    def table(group_by:)
      now = Time.now.utc
      run("source" => "logs", "shape" => "table", "from" => (now - HISTORY).to_f, "to" => now.to_f, "compute" => %w[count],
        "group_by" => group_by, "limit" => 8,
        "filter" => [ Query::Filter.pair("app", @app), "level:#{LEVELS.join(',')}", Query::Filter.quote("message", @message) ].join(" "))
    end

    sig { params(source: String, filter: String, from: Time, to: Time, limit: Integer).returns(T::Array[Row]) }
    def list(source, filter, from:, to:, limit:)
      run("source" => source, "shape" => "list", "from" => from.to_f, "to" => to.to_f, "filter" => filter, "limit" => limit)
    end

    # A reading that cannot be made leaves its section out; the line is
    # already in hand.
    sig { params(params: T::Hash[String, T.untyped]).returns(T::Array[Row]) }
    def run(params)
      Query::Runner.run(Query::Request.from_params(params), @context).fetch(:rows)
    rescue Query::Invalid
      []
    end

    # The line, open in the console.
    sig { returns(T.nilable(String)) }
    def link
      origin = GlassHost.origin
      return nil if origin.nil?

      query = { line: "#{@app}@#{@line['ts']}~#{self.class.mark(@message)}", range: "#{(@at - 15.minutes).to_i}-#{(@at + 15.minutes).to_i + 1}" }.to_query
      "#{origin}/logs?#{query}"
    end
  end
end
