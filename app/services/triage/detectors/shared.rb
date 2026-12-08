# typed: strict
# frozen_string_literal: true

module Triage
  module Detectors
    # One problem in more than one app — or in one, already fixed in
    # another. Read off the other detectors' findings, not off the
    # telemetry: each finding a detector can say the shape of (its
    # Signature) is compared with every other app's, so what crosses a line
    # here is something that crossed a line in each app on its own.
    #
    # Two findings are one problem when their signatures are the same, or
    # when think's embedding model places them together (Kinship). A
    # problem also counts as shared when it ended somewhere: another app
    # said it in the window before and has stopped, or deployed past the
    # same failure — or Devop holds an issue for it in another app that it
    # resolved or fixed (Devop::Remedies), however long ago.
    #
    # The detail is where it says what the apps have in common: whether
    # they began together (something they share changed then) or one after
    # another (a change each of them took), what runs under them all
    # (runtime, agent copy, host), and what the fix was where it was fixed.
    class Shared < Detector
      # The detectors whose findings carry a signature.
      SOURCES = T.let([ LogErrors, Failing, ModelErrors, Deploys ].freeze, T::Array[T.class_of(Detector)])
      # Apps that began this close together began together.
      TOGETHER = T.let(30.minutes, ActiveSupport::Duration)
      # A deploy this long before an app began saying it is the suspect.
      AFTER_DEPLOY = T.let(2.hours, ActiveSupport::Duration)
      # The most apps a detail works up one by one.
      MAX_MEMBERS = 8
      MAX_CHARTS = 4

      # One app's finding of the problem.
      class Member < T::Struct
        const :finding, Finding
        const :signature, Signature
        const :detector, Detector

        extend T::Sig

        sig { returns(String) }
        def app = finding.subject.app.to_s
      end

      # Where the problem ended: an app that said it and stopped.
      class Ended < T::Struct
        const :app, String
        const :how, String
        const :at, T.nilable(Time), default: nil
      end

      # When one app began and stopped saying it, over the range.
      class Onset < T::Struct
        const :member, Member
        # nil when it was already happening as the range began.
        const :first, T.nilable(Time)
        const :last, T.nilable(Time)
        const :deploy, T.nilable(Telemetry::Marker)
      end

      class Reading < T::Struct
        const :groups, T::Hash[Signature, T::Array[Member]]
        const :ended, T::Hash[Signature, T::Array[Ended]]
        const :remedies, T::Hash[String, T::Array[Devop::Remedies::Remedy]]
      end

      sig { override.returns(Kind) }
      def self.kind = Kind::Shared

      sig { override.returns(T::Array[Finding]) }
      def findings
        found = reading.groups.filter_map do |head, members|
          apps = apps_of(members)
          next if apps.empty? || (scan.app && !apps.include?(scan.app))

          fixes = fixes_for(head, members, apps)
          stopped = stopped_for(head, apps)
          next if apps.size < 2 && fixes.empty? && stopped.empty?

          shared_finding(head, members, apps, fixes, stopped)
        end
        (subject = scan.subject) ? found.select { |finding| finding.subject.id == subject.id } : found
      end

      sig { override.params(finding: Finding).returns(Detail) }
      def detail(finding)
        head = T.must(Signature.parse(finding.subject.name))
        members = reading.groups.fetch(head, []).sort_by { |member| -member.finding.score }
        apps = apps_of(members)
        fixes = fixes_for(head, members, apps)
        stopped = stopped_for(head, apps)
        onsets = members.first(MAX_MEMBERS).map { |member| onset(member) }
        pattern = pattern_of(onsets)
        factors = factors_of(apps)
        first = members.first
        source, filter = (first && first.detector.occurrences(first.finding.subject)) || [ "logs", Query::Filter.pair("app", first&.app) ]
        at_risk = factors.select { |row| row["distinguishes"] }.map { |row| row["also"].to_s.split(", ") }.reduce { |one, other| one & other }

        Detail.build(finding: finding,
          description: description(head, apps, pattern, fixes, stopped),
          facts: [
            fact("Problem", head.to_s), fact("Apps", apps.join(", ")), fact("Signature", head.key),
            fact("Began", pattern), fact("Fixed in", fixes.filter_map { |fix| fix["app"] }.uniq.join(", ")),
            fact("Stopped in", stopped.map(&:app).uniq.join(", ")), fact("Also at risk", Array(at_risk).join(", "))
          ].compact,
          evidence: [
            where_table(onsets),
            (fixes.any? ? fixes_table(fixes) : nil),
            (stopped.any? ? table("Where it stopped", [ column("app", "App"), column("how", "How") ], stopped.map { |row| { "app" => row.app, "how" => row.how } }) : nil),
            (factors.any? ? factors_table(factors) : nil),
            *charts(members),
            (head.family == Signature::Family::Log && first ? logs("Latest lines in #{first.app}", filter) : nil)
          ],
          steps: steps(apps, pattern, fixes, stopped, members),
          source: source, filter: filter)
      end

      # Every signature the detectors find in the fleet over this range —
      # what EmbedSignaturesJob gives think to place.
      sig { params(scan: Scan).returns(T::Array[Signature]) }
      def self.signatures_in(scan) = SOURCES.flat_map { |source| scan.found(source).filter_map(&:signature) }.uniq

      private

      sig { returns(Reading) }
      def reading
        @reading ||= T.let(begin
          members = self.members
          raw_ended = ended_raw
          heads = Kinship.heads(scan.household, (members.map(&:signature) + raw_ended.map(&:first)).uniq)
          head = ->(signature) { heads[signature] || signature }
          groups = members.group_by { |member| head.call(member.signature) }
          ended = raw_ended.each_with_object(Hash.new { |hash, key| hash[key] = [] }) { |(signature, row), all| all[head.call(signature)] << row }
          keys = groups.flat_map { |key, group| [ key.key, *group.map { |member| member.signature.key } ] }.uniq
          Reading.new(groups: groups, ended: ended.to_h, remedies: Devop::Remedies.for(keys))
        end, T.nilable(Reading))
      end

      # Every app's findings that carry a signature, read the way the list
      # reads them.
      sig { returns(T::Array[Member]) }
      def members
        fleet = scan.fleet
        SOURCES.flat_map do |source|
          detector = source.new(fleet)
          fleet.found(source).filter_map do |finding|
            signature = finding.signature
            signature && finding.subject.app ? Member.new(finding: finding, signature: signature, detector: detector) : nil
          end
        end
      end

      sig { params(members: T::Array[Member]).returns(T::Array[String]) }
      def apps_of(members) = members.map(&:app).reject(&:empty?).uniq.sort

      # Devop's remedies for the problem in apps that no longer have it:
      # one for an app that still does is a fix that did not hold, not a
      # fix to port.
      sig { params(head: Signature, members: T::Array[Member], apps: T::Array[String]).returns(T::Array[Devop::Remedies::Remedy]) }
      def fixes_for(head, members, apps)
        keys = [ head.key, *members.map { |member| member.signature.key } ].uniq
        keys.flat_map { |key| reading.remedies[key] || [] }.reject { |fix| apps.include?(fix["app"].to_s) }.uniq { |fix| fix["issue_url"] }
      end

      sig { params(head: Signature, apps: T::Array[String]).returns(T::Array[Ended]) }
      def stopped_for(head, apps) = reading.ended.fetch(head, []).reject { |row| apps.include?(row.app) }.uniq(&:app)

      # Where the problem ended inside what Triage reads: error lines an app
      # said in the window before and not since, and failed deploys an app
      # deployed past. Each as the signature it was said with.
      sig { returns(T::Array[[ Signature, Ended ]]) }
      def ended_raw = ended_logs + ended_deploys

      sig { returns(T::Array[[ Signature, Ended ]]) }
      def ended_logs
        fleet = scan.fleet
        reading = { source: "logs", group_by: %w[app message], compute: %w[count], filter: fleet.filter(LogErrors::LEVELS), limit: 100 }
        still = fleet.table(**reading).to_set { |row| [ row["app"], Signature.of(Signature::Family::Log, row["message"].to_s) ] }
        fleet.table(**reading, baseline: true).filter_map do |row|
          signature = Signature.of(Signature::Family::Log, row["message"].to_s)
          next if signature.nil? || row["app"].nil? || still.include?([ row["app"], signature ])

          [ signature, Ended.new(app: row["app"].to_s,
            how: "said it #{Words.count(row['count'])} times in the #{span(window.baseline_to - window.baseline_from)} before, and not since") ]
        end
      end

      sig { returns(T::Array[[ Signature, Ended ]]) }
      def ended_deploys
        markers = Markers.within(scan.context, from: window.baseline_from, to: window.to, limit: 500, kinds: %w[deploy incident])
          .select { |marker| marker.app_id && marker.attrs.is_a?(Hash) && marker.attrs["fog"] == "deploy" }
        markers.group_by(&:app_id).flat_map do |app_id, deploys|
          ordered = deploys.sort_by(&:ts)
          ordered.each_with_index.filter_map do |marker, index|
            line = marker.attrs["failure"].to_s.squish.presence
            next if marker.attrs["status"].to_s != "failed" || line.nil?

            past = ordered[(index + 1)..]&.find { |later| later.attrs["status"].to_s != "failed" }
            signature = Signature.of(Signature::Family::Deploy, line)
            next if past.nil? || signature.nil?

            [ signature, Ended.new(app: scan.context.slug(app_id).to_s, at: past.ts.utc,
              how: "deploy ##{marker.attrs['rev']} failed on it at #{marker.ts.utc.iso8601}; ##{past.attrs['rev']} deployed at #{past.ts.utc.iso8601}") ]
          end
        end
      end

      sig do
        params(head: Signature, members: T::Array[Member], apps: T::Array[String], fixes: T::Array[Devop::Remedies::Remedy],
          stopped: T::Array[Ended]).returns(Finding)
      end
      def shared_finding(head, members, apps, fixes, stopped)
        elsewhere = (fixes.filter_map { |fix| fix["app"]&.to_s } + stopped.map(&:app)).uniq
        top = members.map { |member| member.finding.score }.max.to_f
        score = top + [ 8 * (apps.size - 1), 24 ].min + (elsewhere.any? ? 12 : 0)
        title =
          if apps.size > 1 then "#{list(apps)} #{phrase(head, plural: true)}"
          else "#{apps.first} #{phrase(head, plural: false)} — #{elsewhere.any? ? "fixed in #{list(elsewhere)}" : 'fixed elsewhere'}"
          end
        summary = [
          apps.size > 1 ? "The same #{noun(head)} in #{apps.size} apps: #{list(apps)}." : "#{apps.first} still has it.",
          *fixes.first(2).map { |fix| fix_sentence(fix) },
          *stopped.first(2).map { |row| "It stopped in #{row.app}: #{row.how}." }
        ].join(" ")
        finding(Subject.new(kind: self.class.kind, app: nil, work: nil, name: head.to_s), score: score, title: title, summary: summary,
          figures: { "apps" => apps, "fixed_in" => fixes.filter_map { |fix| fix["app"] }.uniq,
                     "stopped_in" => stopped.map(&:app), "members" => members.map { |member| member.finding.subject.id } })
          .signed(head)
      end

      sig { params(head: Signature, plural: T::Boolean).returns(String) }
      def phrase(head, plural:)
        text = Words.clip(head.text, 90)
        family = head.family
        case family
        when Signature::Family::Log then "#{plural ? 'log' : 'logs'} “#{text}”"
        when Signature::Family::Error then "#{plural ? 'fail' : 'fails'} with #{text}"
        when Signature::Family::Model then "#{plural ? 'fail' : 'fails'} calling #{text}"
        when Signature::Family::Deploy then "failed to deploy on “#{text}”"
        else T.absurd(family)
        end
      end

      sig { params(head: Signature).returns(String) }
      def noun(head)
        family = head.family
        case family
        when Signature::Family::Log then "error line"
        when Signature::Family::Error then "error"
        when Signature::Family::Model then "failing model"
        when Signature::Family::Deploy then "deploy failure"
        else T.absurd(family)
        end
      end

      sig { params(fix: Devop::Remedies::Remedy).returns(String) }
      def fix_sentence(fix)
        merged = fix.dig("fix", "merged_at")
        if merged
          "Devop fixed it in #{fix['app'] || 'another system'} — “#{Words.clip(fix.dig('fix', 'title'), 80)}”, merged #{date(merged)}."
        else
          "Devop resolved it in #{fix['app'] || 'another system'}#{fix['resolved_at'] ? " on #{date(fix['resolved_at'])}" : ''}."
        end
      end

      # When the member began and stopped, by the count of its occurrences
      # over the range; a deploy failure is the moment it failed.
      sig { params(member: Member).returns(Onset) }
      def onset(member)
        subject = member.finding.subject
        reading = member.detector.occurrences(subject)
        first, last =
          if reading
            source, filter = reading
            answer = scan.fleet.timeseries(source: source, filter: filter, compute: %w[count])
            times = Array(answer[:times])
            values = Array(answer[:series]&.first&.dig(:values))
            seen = values.each_index.select { |index| values[index].to_f.positive? }
            began, ended = seen.first, seen.last
            # Seen in the first bucket: it was already happening.
            [ began&.positive? ? Time.at(times[began].to_f).utc : nil, ended ? Time.at(times[ended].to_f).utc : nil ]
          else
            at = Time.at(member.finding.figures["failed_at"].to_f).utc
            [ at, at ]
          end
        deploy = first.nil? ? nil : Markers.within(scan.context, from: first - AFTER_DEPLOY, to: first, limit: 1, app: member.app, kinds: %w[deploy]).first
        Onset.new(member: member, first: first, last: last, deploy: deploy)
      end

      # Whether the apps began together, one after another, or before the
      # range: a sentence.
      sig { params(onsets: T::Array[Onset]).returns(T.nilable(String)) }
      def pattern_of(onsets)
        return nil if onsets.size < 2

        known = onsets.filter_map(&:first).sort
        before = onsets.count { |onset| onset.first.nil? }
        return "before the range, in every app" if known.empty?

        spread = T.must(known.last) - T.must(known.first)
        sentence =
          if known.size > 1 && spread <= TOGETHER.to_f then "together, within #{Words.elapsed(spread * 1000)} of each other from #{T.must(known.first).iso8601}"
          elsif known.size > 1 then "one after another, over #{Words.elapsed(spread * 1000)} from #{T.must(known.first).iso8601}"
          else "at #{T.must(known.first).iso8601}"
          end
        before.positive? ? "#{sentence} (already happening as the range began in #{before})" : sentence
      end

      # What runs under the apps, from their processes' own accounts: the
      # values every affected app shares, and the other apps that share
      # each — the ones that also run what the affected apps have in common.
      sig { params(apps: T::Array[String]).returns(T::Array[Row]) }
      def factors_of(apps)
        ids = scan.context.app_ids
        processes = Telemetry::AgentProcess.where(app_id: ids, last_seen_at: window.from..).to_a
        by_app = processes.group_by { |process| scan.context.slug(process.app_id).to_s }
        values = by_app.transform_values do |group|
          group.flat_map { |process| facts_of(process).to_a }.group_by(&:first).transform_values do |pairs|
            pairs.map(&:last).tally.max_by(&:last)&.first
          end
        end
        affected = apps.filter_map { |app| values[app] }
        return [] if affected.size < [ apps.size, 1 ].max || affected.empty?

        others = values.keys - apps
        T.must(affected.first).filter_map do |factor, value|
          next if value.nil? || affected.any? { |facts| facts[factor] != value }

          also = others.select { |app| values.dig(app, factor) == value }.sort
          { "factor" => factor, "value" => value, "also" => also.join(", ").presence || "none",
            "distinguishes" => others.any? && also.size < others.size }
        end.sort_by { |row| [ row["distinguishes"] ? 0 : 1, row["factor"] ] }
      end

      FACTOR_KEYS = T.let(%w[ruby rails node go client agent agent_digest server].freeze, T::Array[String])

      sig { params(process: Telemetry::AgentProcess).returns(T::Hash[String, String]) }
      def facts_of(process)
        runtime = process.runtime.is_a?(Hash) ? process.runtime : {}
        facts = runtime.slice(*FACTOR_KEYS).transform_values(&:to_s).reject { |_, value| value.empty? }
        facts["host"] = process.host.to_s if process.host.present?
        facts
      end

      sig { params(onsets: T::Array[Onset]).returns(Evidence) }
      def where_table(onsets)
        rows = onsets.map do |onset|
          member = onset.member
          deploy = onset.deploy
          { "app" => member.app, "kind" => member.finding.subject.kind.serialize.tr("_", " "), "title" => member.finding.title,
            "first" => onset.first&.to_f, "last" => onset.last&.to_f, "score" => member.finding.score,
            "after" => deploy && [ deploy.title, deploy.release&.first(12) ].compact.join(" · ") }.compact
        end
        table("Where it is", [ column("app", "App"), column("kind", "Found as"), column("title", "Finding"), column("first", "Began", "time"),
          column("last", "Last", "time"), column("after", "Deploy before it began"), column("score", "Score") ], rows,
          note: "Each app's own finding, and when it began in the range — blank when it was already happening as the range began.")
      end

      sig { params(fixes: T::Array[Devop::Remedies::Remedy]).returns(Evidence) }
      def fixes_table(fixes)
        rows = fixes.map do |fix|
          { "app" => fix["app"], "title" => fix["title"], "fix" => fix.dig("fix", "title"), "pull" => fix.dig("fix", "pull_url") || fix["issue_url"],
            "when" => (time = fix.dig("fix", "merged_at") || fix["resolved_at"]) && Time.iso8601(time.to_s).to_f }.compact
        rescue ArgumentError
          { "app" => fix["app"], "title" => fix["title"] }.compact
        end
        table("What Devop fixed elsewhere", [ column("app", "App"), column("title", "Issue"), column("fix", "Fix"), column("pull", "Pull request"),
          column("when", "When", "time") ], rows, note: "Devop's issues for the same problem in other apps, resolved or fixed — the change to port.")
      end

      sig { params(factors: T::Array[Row]).returns(Evidence) }
      def factors_table(factors)
        table("What the apps have in common", [ column("factor", "Factor"), column("value", "Value"), column("also", "Also on (not affected)") ],
          factors, note: "What every affected app's processes report. A value the unaffected apps mostly do not share is the likelier cause; " \
                         "an unaffected app that shares it may be next.")
      end

      sig { params(members: T::Array[Member]).returns(T::Array[Evidence]) }
      def charts(members)
        members.first(MAX_CHARTS).filter_map do |member|
          reading = member.detector.occurrences(member.finding.subject)
          next if reading.nil?

          source, filter = reading
          chart("#{member.app} — how often", scan.chart(source: source, filter: filter, compute: %w[count]))
        end
      end

      sig do
        params(head: Signature, apps: T::Array[String], pattern: T.nilable(String), fixes: T::Array[Devop::Remedies::Remedy],
          stopped: T::Array[Ended]).returns(String)
      end
      def description(head, apps, pattern, fixes, stopped)
        parts = [
          "Triage found the same #{noun(head)} " \
          "#{apps.size > 1 ? "in #{apps.size} apps" : "in #{apps.first}, and it has been dealt with in another app"} — " \
          "compared by what was said with each app's own details taken out#{AppSetting.cached.triage_embedding_model.present? ? ', or placed together by think’s embedding model' : ''}. " \
          "A problem several apps have is usually something they share: a library they all vendor or depend on, a service they " \
          "all call, the machine under them, or a pattern copied from one to the next. Fixing it where it lives fixes it in every one."
        ]
        if pattern&.start_with?("together")
          parts << "They began together, which points at something they share changing at that moment rather than at each app's own code."
        elsif pattern&.start_with?("one after another")
          parts << "They began one after another — look for a change each of them took, such as a dependency or a vendored library " \
                   "updated in each deploy listed below."
        end
        parts << "Where it was fixed already, that fix is the first thing to port." if fixes.any? || stopped.any?
        parts.join(" ")
      end

      sig do
        params(apps: T::Array[String], pattern: T.nilable(String), fixes: T::Array[Devop::Remedies::Remedy], stopped: T::Array[Ended],
          members: T::Array[Member]).returns(T::Array[String])
      end
      def steps(apps, pattern, fixes, stopped, members)
        [
          *fixes.first(2).map { |fix| "Read Devop's fix in #{fix['app'] || 'the other system'} (#{fix.dig('fix', 'pull_url') || fix['issue_url']}) and make the same change in #{list(apps)}." },
          *stopped.first(2).map { |row| "Find what changed in #{row.app} when it stopped — its deploy then — and make the same change in #{list(apps)}." },
          (pattern&.start_with?("together") ? "Read what the apps have in common below and what changed in it when they began: think, fog, the host, a service they all call." : nil),
          (pattern&.start_with?("one after another") ? "Read each app's deploy just before it began, and look for a dependency or vendored library they all changed." : nil),
          "Fix it where it lives, once, if it lives in one place — a vendored library is synced again (bin/sync-client), a gem bumped in each app.",
          "Each app's own finding has its evidence: #{members.first(4).map { |member| member.finding.title }.join('; ')}.",
          "Done when none of #{list(apps)} says it."
        ].compact
      end

      sig { params(names: T::Array[String]).returns(String) }
      def list(names)
        shown = names.first(4)
        rest = names.size - shown.size
        return "#{shown.join(', ')} and #{rest} more" if rest.positive?

        shown.size > 1 ? "#{T.must(shown[0..-2]).join(', ')} and #{shown.last}" : shown.join
      end

      sig { params(seconds: Float).returns(String) }
      def span(seconds) = seconds >= 2.days.to_f ? "#{(seconds / 1.day.to_f).round} days" : "#{(seconds / 1.hour.to_f).round} hours"

      sig { params(value: T.untyped).returns(String) }
      def date(value)
        Time.iso8601(value.to_s).utc.to_date.iso8601
      rescue ArgumentError
        value.to_s
      end
    end
  end
end
