# typed: strict
# frozen_string_literal: true

module Triage
  module Detectors
    # An app that stopped reporting, one that went quiet and came back, or
    # an agent shedding what it collects: either way the rest of Triage is
    # reading less than happened.
    #
    # A stop is worked up into what Glass holds about the moment it began
    # (Silence): how the app ended, by its last log lines; whether fog saw
    # the container down or the agent merely lost its way here; how full
    # its memory was; and what else happened across the fleet just then.
    class Reporting < Detector
      # A process that reported within this long and is quiet now has
      # stopped, not finished.
      RECENTLY = T.let(1.day, ActiveSupport::Duration)
      STOPPED = "stopped"
      OUTAGE = "outage"
      SHEDDING = "shedding"
      # Shedding less than this of what the agents collected leaves no gap
      # anyone could see in a chart: a burst the buffer absorbed but for a
      # few records.
      MIN_SHED_SHARE = 0.01

      # How an app's last lines say it ended.
      class Ending < T::Enum
        enums do
          # It logged its own shutdown: it was told to stop.
          Clean = new("clean")
          # Its last lines are errors.
          Error = new("error")
          # It was logging, then nothing.
          Abrupt = new("abrupt")
          # It ships no lines to judge by.
          Unknown = new("unknown")
        end
      end

      # What a process says on its way out when asked to stop: Puma, Solid
      # Queue, Sidekiq, Node's and Go's usual words for it.
      GOODBYE = T.let(/shut(ting)?[ -]?down|terminated gracefully|gracefully stopp|supervisor stopped|SIGTERM|SIGINT|received TERM|\bexiting\b/i, Regexp)
      # The last lines read to judge an ending, and how many of the newest
      # being errors makes it one.
      LAST_LINES = 30
      LAST_WORDS = 5
      # How far either side of the last report the evidence looks.
      AROUND = T.let(15.minutes.to_i, Integer)
      # A deploy or restart this close before the last report is the first
      # suspect.
      JUST_BEFORE = T.let(5.minutes.to_i, Integer)
      # Memory this close to its limit is the kernel's to take.
      NEAR_LIMIT = 0.9

      sig { override.returns(Kind) }
      def self.kind = Kind::Reporting

      sig { override.returns(T::Array[Finding]) }
      def findings
        found = processes.group_by { |process| scan.context.slug(process.app_id) }.flat_map do |app, members|
          by_kind = members.group_by(&:kind)
          [ *stopped(app, members, by_kind), outage(app, members), *by_kind.map { |kind, of_kind| shedding(app, kind, of_kind) } ]
        end
        found.compact.select { |finding| (subject = scan.subject).nil? || finding.subject.id == subject.id }
      end

      sig { override.params(finding: Finding).returns(Detail) }
      def detail(finding)
        subject = finding.subject
        members = processes.select do |process|
          scan.context.slug(process.app_id) == subject.app && (subject.work.nil? || subject.name == OUTAGE || process.kind == subject.work)
        end
        return shedding_detail(finding, members) if subject.name == SHEDDING

        silences = Silence.among(members)
        past = silences.select { |silence| in_range?(silence) }
        silence = T.must(subject.name == OUTAGE ? past.last : silences.last)
        explain(finding, silence, subject.name == OUTAGE ? past : [])
      end

      # A stop, from the last report to now; a time it went quiet and came
      # back, each such time in range. Shedding is not a stretch: the
      # agents count what they dropped, not when.
      sig { override.params(finding: Finding).returns(T.nilable(T::Array[[ Time, Time ]])) }
      def stretches(finding)
        subject = finding.subject
        case subject.name
        when STOPPED
          last = finding.figures["last_seen_at"]
          last.is_a?(Numeric) ? [ [ Time.at(last).utc, window.to ] ] : nil
        when OUTAGE
          members = processes.select { |process| scan.context.slug(process.app_id) == subject.app }
          Silence.among(members).select { |silence| in_range?(silence) }.map { |silence| [ silence.from.to_time.utc, T.must(silence.to).to_time.utc ] }
        end
      end

      private

      sig { returns(T::Array[Telemetry::AgentProcess]) }
      def processes
        @processes ||= T.let(begin
          ids = scan.app ? [ scan.context.app_id(T.must(scan.app)) ].compact : scan.context.app_ids
          # A day before the range as well: what ran before a silence says
          # whether it was a service that stopped or a task that finished.
          since = [ RECENTLY.ago, window.from - RECENTLY ].min
          Telemetry::AgentProcess.where(app_id: ids, last_seen_at: since..).to_a
        end, T.nilable(T::Array[Telemetry::AgentProcess]))
      end

      # Quiet now: the whole app when nothing of it reports, else each kind
      # of process that has none live while another kind carries on. Only
      # a range that reaches the present can say "now".
      sig do
        params(app: T.nilable(String), members: T::Array[Telemetry::AgentProcess],
          by_kind: T::Hash[String, T::Array[Telemetry::AgentProcess]]).returns(T::Array[Finding])
      end
      def stopped(app, members, by_kind)
        return [] unless window.current?

        groups = T.let(members.any?(&:live?) ? by_kind.to_a : [ [ nil, members ] ], T::Array[[ T.nilable(String), T::Array[Telemetry::AgentProcess] ]])
        groups.filter_map do |kind, group|
          silence = Silence.among(group).last
          next if silence.nil? || silence.over? || silence.from < RECENTLY.ago
          # One kind gone while the rest carries on, having run only
          # briefly: a rake task, a console, a one-off — it finished.
          next if kind && !silence.service?

          count = silence.processes.size
          finding(Subject.new(kind: self.class.kind, app: app, work: kind, name: STOPPED), score: 80,
            title: kind ? "#{app}'s #{kind} processes stopped reporting" : "#{app} stopped reporting",
            summary: "#{count} #{kind} #{'process'.pluralize(count)} reported until #{silence.from.utc.iso8601}; " \
                     "nothing has for #{Words.elapsed(silence.seconds * 1000)}.".squish,
            figures: { "processes" => count, "last_seen_at" => silence.from.to_f })
        end
      end

      # Quiet in the range, and back since. One finding an app however
      # often it happened — its answer (dismissed, ignored) is about the
      # app's habit, and the latest time is the one worked up.
      sig { params(app: T.nilable(String), members: T::Array[Telemetry::AgentProcess]).returns(T.nilable(Finding)) }
      def outage(app, members)
        past = Silence.among(members).select { |silence| in_range?(silence) }
        latest = past.last
        return nil if latest.nil?

        total = past.sum(&:seconds)
        finding(Subject.new(kind: self.class.kind, app: app, work: nil, name: OUTAGE), score: 35 + 30 * scale(total / 60, 60.0),
          title: past.size == 1 ? "#{app} went quiet for #{Words.elapsed(total * 1000)}" : "#{app} went quiet #{past.size} times",
          summary: "Nothing reported between #{latest.from.utc.iso8601} and #{T.must(latest.to).utc.iso8601}" \
                   "#{past.size == 1 ? '' : " — the latest of #{past.size} times in range, #{Words.elapsed(total * 1000)} in all"}.",
          figures: { "count" => past.size, "seconds" => total.round, "from" => latest.from.to_f, "to" => T.must(latest.to).to_f })
      end

      sig { params(silence: Silence).returns(T::Boolean) }
      def in_range?(silence) = silence.over? && silence.from >= window.from && silence.from < window.to

      sig { params(app: T.nilable(String), kind: String, members: T::Array[Telemetry::AgentProcess]).returns(T.nilable(Finding)) }
      def shedding(app, kind, members)
        return nil unless window.current?

        live = members.select(&:live?)
        shed = live.sum { |process| process.dropped.sum { |_, count| count.to_i } }
        return nil if shed.zero?

        sent = live.sum(&:records)
        share = shed.to_f / (sent + shed)
        return nil if share < MIN_SHED_SHARE

        finding(Subject.new(kind: self.class.kind, app: app, work: kind, name: SHEDDING), score: 25 + 40 * scale(share, 0.2),
          title: "#{app}'s #{kind} agents are shedding telemetry",
          summary: "Live #{kind} processes have dropped #{Words.count(shed)} records since they started — " \
                   "#{Words.percent(share)} of what they collected.",
          figures: { "shed" => shed, "records" => sent, "share" => share })
      end

      sig { params(finding: Finding, members: T::Array[Telemetry::AgentProcess]).returns(Detail) }
      def shedding_detail(finding, members)
        subject = finding.subject
        Detail.build(finding: finding,
          description: "An agent drops what it cannot send rather than slow the app down — so " \
                       "these counts are telemetry that never arrived, and every figure for #{subject.app} undercounts. " \
                       "Usually a buffer too small for a burst, or batches failing to send (a 429 from Glass shedding, " \
                       "a slow network).",
          facts: [ fact("App", subject.app), fact("Process kind", subject.work), fact("Processes", members.size) ].compact,
          evidence: [ process_table(members), markers(subject.app) ],
          steps: [
            "Read which record types were shed: spans and logs are the usual ones under a burst.",
            "Lower the volume at the source (log level, trace sampling in Settings › Apps) or raise the agent's buffer.",
            "Done when the shed counts stop growing."
          ],
          source: "transactions", filter: subject_filter(subject))
      end

      # A silence, worked up: `past` is every one in range when the finding
      # is about more than this one.
      sig { params(finding: Finding, silence: Silence, past: T::Array[Silence]).returns(Detail) }
      def explain(finding, silence, past)
        subject = finding.subject
        filter = [ subject_filter(subject), subject.work && Query::Filter.pair("process", subject.work) ].compact.join(" ")
        lines = scan.list(source: "logs", filter: filter, limit: LAST_LINES, between: [ silence.from - JUST_BEFORE, silence.from + 60 ])
        ending = ending_of(lines)
        up = fog_up(subject, silence)
        memory = memory_share(subject, silence)
        nearby = nearby_markers(subject, silence)
        hosts = silence.processes.map(&:host).uniq.size
        Detail.build(finding: finding,
          description: [ opening(silence), ENDINGS.fetch(ending), fog_says(up), memory_says(memory), suspect(nearby, silence) ].compact.join(" "),
          facts: [
            fact("App", subject.app), fact("Process kind", subject.work),
            fact("Last report", silence.from.utc.iso8601), fact(silence.over? ? "Back at" : "Quiet for", silence.to&.utc&.iso8601 || Words.elapsed(silence.seconds * 1000)),
            fact("Processes", "#{silence.processes.size} on #{hosts} #{'host'.pluralize(hosts)}"),
            fact("How it ended", ENDING_FACTS.fetch(ending)),
            fact("Fog saw", up.nil? ? nil : (up ? "the container up throughout" : "the container down")),
            fact("Fog says now", silence.over? ? nil : fog_now(subject)),
            fact("Memory before", memory && "#{Words.percent(memory)} of its limit")
          ].compact,
          evidence: [
            Evidence.new(type: Evidence::Type::Logs, title: "The last lines before it went quiet",
              note: "Newest first, from every process of it — a shutdown it logged is a stop it was asked for.",
              rows: lines.first(15).map { |row| row.slice("ts", "app", "level", "message", "source", "release", "trace").compact }),
            logs("Errors in the half hour before", "#{filter} #{LogErrors::LEVELS}", limit: 8, between: [ silence.from - 1800, silence.from + 60 ]),
            Evidence.new(type: Evidence::Type::Markers, title: "What else happened around then", rows: nearby,
              note: "Deploys, restarts and health changes across the fleet within #{AROUND / 60} minutes of the last report."),
            around(silence, "What fog saw of the container", { "source" => "metrics", "metric" => Fog::Sync::UP, "compute" => %w[min] }, subject,
              note: "1 while the container runs and passes its health check, 0 while it does not."),
            around(silence, "Container memory", { "source" => "metrics", "metric" => "fog.container.memory_bytes", "compute" => %w[max] }, subject,
              note: "A climb to the limit before the last report is the kernel killing it."),
            around(silence, "Work, up to the last report", { "source" => "transactions", "compute" => %w[count errors], "group_by" => %w[kind] }, subject,
              note: "Requests, jobs and runs either side of the silence."),
            process_table(silence.processes, title: "The processes that went quiet"),
            (past.size > 1 ? table("Every time in range", [ column("from", "Last report", "time"), column("to", "Back at", "time"), column("seconds", "Quiet for", "s") ],
              past.reverse.map { |each| { "from" => each.from.to_f, "to" => each.to&.to_f, "seconds" => each.seconds.round } }) : nil)
          ],
          steps: steps(subject, silence, ending, up),
          source: "logs", filter: filter)
      end

      ENDINGS = T.let({
        Ending::Clean => "Its last log lines are a clean shutdown: it was told to stop — a deploy, a restart, someone or something " \
                         "stopping the container — and it did not crash.",
        Ending::Error => "The last thing it logged was an error: read the lines below, it may have died of it.",
        Ending::Abrupt => "It went quiet mid-work with no shutdown logged: killed outright (out of memory, a kill -9, the host going " \
                          "away), or still running and cut off from Glass.",
        Ending::Unknown => "It ships no log lines for that moment, so how it ended is not on record here."
      }.freeze, T::Hash[Ending, String])

      ENDING_FACTS = T.let({
        Ending::Clean => "a clean shutdown — it was told to stop", Ending::Error => "logging errors",
        Ending::Abrupt => "abruptly — no shutdown logged", Ending::Unknown => "no log lines to say"
      }.freeze, T::Hash[Ending, String])

      sig { params(lines: T::Array[Row]).returns(Ending) }
      def ending_of(lines)
        return Ending::Unknown if lines.empty?
        return Ending::Clean if lines.any? { |line| line["message"].to_s.match?(GOODBYE) }

        lines.first(LAST_WORDS).any? { |line| %w[error fatal].include?(line["level"]) } ? Ending::Error : Ending::Abrupt
      end

      sig { params(silence: Silence).returns(String) }
      def opening(silence)
        count = silence.processes.size
        hosts = silence.processes.map(&:host).uniq.size
        together = count > 1 ? ", all within #{Words.elapsed(silence.spread * 1000)} of each other" : ""
        after = silence.over? ? "nothing reported for #{Words.elapsed(silence.seconds * 1000)}, until #{T.must(silence.to).utc.iso8601}" : "nothing has reported since"
        "#{count} #{'process'.pluralize(count)} on #{hosts} #{'host'.pluralize(hosts)} last reported at #{silence.from.utc.iso8601}#{together}, and #{after}."
      end

      # Whether fog saw the container up through the silence: false when it
      # was down at any reading, true when up at every one, nil when fog
      # has none (not a fog app, or a silence between two readings).
      sig { params(subject: Subject, silence: Silence).returns(T.nilable(T::Boolean)) }
      def fog_up(subject, silence)
        low = gauge(subject, Fog::Sync::UP, "min", silence.from + 30, silence.to || Time.now.utc)
        low && low >= 1.0
      end

      sig { params(up: T.nilable(T::Boolean)).returns(String) }
      def fog_says(up)
        case up
        when false then "Fog saw its container down in that stretch, so the app itself was not running — this is not an agent that lost its way to Glass."
        when true then "Fog says its container kept running and passing its health check, so the app was up: it is its agent that stopped " \
                       "reaching Glass — a revoked or replaced ingest key, GLASS_URL, the network between them."
        else "Fog has no reading of its container for that stretch, so Glass cannot tell a stopped app from an agent that cannot reach it."
        end
      end

      # What fog holds of the app at this minute (App#fog_state).
      sig { params(subject: Subject).returns(T.nilable(String)) }
      def fog_now(subject)
        state = scan.household.apps.find_by(slug: subject.app)&.fog_state || {}
        return nil if state["state"].blank?

        [ state["state"], state["healthy"] == false ? "unhealthy" : nil, state["rev"] && "rev #{state['rev']}" ].compact.join(" · ")
      end

      # The container's memory as a share of its limit in the minutes
      # before the last report.
      sig { params(subject: Subject, silence: Silence).returns(T.nilable(Float)) }
      def memory_share(subject, silence)
        used = gauge(subject, "fog.container.memory_bytes", "max", silence.from - 600, silence.from)
        limit = gauge(subject, "fog.container.memory_limit_bytes", "max", silence.from - 600, silence.from)
        used && limit && limit.positive? ? used / limit : nil
      end

      sig { params(share: T.nilable(Float)).returns(T.nilable(String)) }
      def memory_says(share)
        return nil if share.nil? || share < NEAR_LIMIT

        "Its container was using #{Words.percent(share)} of its memory limit just before: suspect the kernel's out-of-memory killer."
      end

      # One figure of one of fog's gauges for the app over a stretch; nil
      # when there is no reading.
      sig { params(subject: Subject, metric: String, compute: String, from: Time, to: Time).returns(T.nilable(Float)) }
      def gauge(subject, metric, compute, from, to)
        return nil if to <= from

        rows = scan.table(source: "metrics", metric: metric, group_by: [], compute: [ compute ], filter: subject_filter(subject), between: [ from, to ])
        rows.first&.fetch(compute, nil)&.to_f
      rescue Query::Invalid
        nil
      end

      # Markers of every app either side of the last report, newest first:
      # the app's own of any kind, the rest of the fleet's deploys, restarts
      # and incidents — an app that is stopped is often stopped by
      # something that happened to its host or its platform.
      sig { params(subject: Subject, silence: Silence).returns(T::Array[Row]) }
      def nearby_markers(subject, silence)
        found = Markers.within(scan.context, from: silence.from - AROUND, to: silence.from + AROUND, limit: 40)
        found.filter_map do |marker|
          app = marker.app_id ? scan.context.slug(marker.app_id) : "fleet"
          next if app != subject.app && MARKER_KINDS.exclude?(marker.kind)

          { "ts" => marker.ts.to_f, "kind" => marker.kind, "title" => app == subject.app ? marker.title : "#{app}: #{marker.title}",
            "release" => marker.release }.compact
        end
      end

      # The deploy or restart closest before the last report, anywhere in
      # the fleet, as a sentence.
      sig { params(nearby: T::Array[Row], silence: Silence).returns(T.nilable(String)) }
      def suspect(nearby, silence)
        before = nearby.find { |row| %w[deploy restart].include?(row["kind"]) && row["ts"] <= silence.from.to_f && row["ts"] >= (silence.from - JUST_BEFORE).to_f }
        return nil if before.nil?

        "#{Words.elapsed((silence.from.to_f - before['ts']) * 1000)} before the last report: “#{before['title']}” — the first suspect."
      end

      # A chart of the stretch around a silence rather than of the range:
      # the half hour before it to a quarter of an hour after it ended.
      sig { params(silence: Silence, title: String, query: Row, subject: Subject, note: String).returns(Evidence) }
      def around(silence, title, query, subject, note:)
        to = [ (silence.to || Time.now.utc) + AROUND, Time.now.utc ].min
        chart(title, { "shape" => "timeseries", "from" => (silence.from - 2 * AROUND).to_f, "to" => to.to_f, "filter" => subject_filter(subject) }.merge(query), note: note)
      end

      sig { params(members: T::Array[Telemetry::AgentProcess], title: String).returns(Evidence) }
      def process_table(members, title: "Processes")
        rows = members.map do |process|
          { "kind" => process.kind, "host" => process.host, "pid" => process.pid, "release" => process.release,
            "started_at" => process.started_at&.to_f, "last_seen_at" => process.last_seen_at.to_f,
            "live" => process.live? ? "yes" : "no", "records" => process.records,
            "shed" => process.dropped.select { |_, count| count.to_i.positive? }.map { |type, count| "#{type} #{count}" }.join(", ") }
        end
        table(title, [ column("kind", "Kind"), column("host", "Host"), column("pid", "PID"), column("release", "Release", "sha"), column("live", "Live"),
          column("started_at", "Started", "time"), column("last_seen_at", "Last report", "time"), column("records", "Records"), column("shed", "Shed") ], rows)
      end

      sig { params(subject: Subject, silence: Silence, ending: Ending, up: T.nilable(T::Boolean)).returns(T::Array[String]) }
      def steps(subject, silence, ending, up)
        done = silence.over? ? "Done when what stopped it is known, and whether it will again." : "Done when #{subject.app} reports again (Fleet shows it live)."
        if up
          return [ "The app is up; its agent is not getting through. Check its ingest key in Settings › Apps (revoked, replaced?) and GLASS_URL in its environment.",
            "Read the container's own logs in fog for the agent's warnings: a 401, a refused connection, a timeout.", done ]
        end

        cause =
          case ending
          when Ending::Clean
            [ "Something asked it to stop. Match the last report against the markers: a deploy of the app, of fog itself, or of its host's other apps.",
              "Fog's activity log names who stopped, restarted or deployed it at that moment." ]
          when Ending::Error
            [ "Read the errors before it went quiet, and open the request or job that logged the last one (get_trace)." ]
          when Ending::Abrupt, Ending::Unknown
            [ "Read the memory chart: a climb to the limit before the last report is an out-of-memory kill — raise the limit or find what grew.",
              "Look for other apps going quiet or unhealthy at the same moment in the markers: that is the host or the platform, not this app.",
              "Read the container's exit code and last output in fog: Glass only holds what the agent managed to send." ]
          else T.absurd(ending)
          end
        start = silence.over? ? nil : "If nothing is bringing it back, start it in fog — and find out why fog left it down."
        [ *cause, start, done ].compact
      end
    end
  end
end
