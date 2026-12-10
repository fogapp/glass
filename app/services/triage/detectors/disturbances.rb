# typed: strict
# frozen_string_literal: true

module Triage
  module Detectors
    # Something the apps stand on broke, and their errors were its: said
    # once, here, in place of each app's finding of the same lost connection
    # (Scan#found leaves those out), and of each app it silenced — restarted
    # by a failing health check — and heard again soon after. An outage like the ones before it is a
    # notice — the record that it happened and what it explains. One that is
    # not like them is the problem: still going, far longer than usual, one
    # of several in a week, or with apps still failing after it ended.
    #
    # Glass keeps its telemetry in the same Postgres, so what it knows of
    # the outage itself is what fog recorded (Fog::Outages); what it knows of
    # the apps is the edges, and fog's count of the errors Flare filed under
    # the outage.
    class Disturbances < Detector
      # Longer than this is long when there is nothing to compare with.
      LONG = T.let(5.minutes, ActiveSupport::Duration)
      # Longer than this many times the typical one is not like the others.
      TYPICAL_TIMES = 3
      # The earlier outages needed for a typical one.
      MIN_HISTORY = 3
      # This many unplanned in a week is a pattern, not an event.
      OFTEN = 3
      WEEK = T.let(7.days, ActiveSupport::Duration)
      # Markers either side of it, across the fleet.
      AROUND = T.let(5.minutes, ActiveSupport::Duration)

      # One way it was not like the others, and how much that weighs.
      class Outlier < T::Struct
        const :sentence, String
        const :weight, Integer
      end

      sig { override.returns(Kind) }
      def self.kind = Kind::Disturbance

      sig { override.returns(T::Array[Finding]) }
      def findings
        found = scan.disturbances.filter_map do |disturbance|
          next unless disturbance.overlaps?(window.from, window.to)

          measured = measured(disturbance)
          explained, lingering = measured.partition(&:explained?)
          next if scan.app && !apps_of(disturbance, measured).include?(scan.app)

          outliers = outliers(disturbance, lingering)
          next if disturbance.planned && explained.empty? && outliers.empty?

          score = (disturbance.planned ? 5 : 20) + outliers.sum(&:weight)
          finding(Subject.new(kind: self.class.kind, app: nil, work: disturbance.cause.serialize, name: disturbance.name), score: score,
            title: title(disturbance), summary: summary(disturbance, explained, outliers),
            figures: { "seconds" => disturbance.seconds(window.to).round, "planned" => disturbance.planned, "ongoing" => !disturbance.over?,
                       "explained" => explained.size, "lingering" => lingering.size, "counted" => disturbance.counted.values.sum,
                       "typical_seconds" => typical(disturbance)&.round, "outlier" => outliers.any? })
        end
        (subject = scan.subject) ? found.select { |finding| finding.subject.id == subject.id } : found
      end

      sig { override.params(finding: Finding).returns(Detail) }
      def detail(finding)
        disturbance = T.must(scan.disturbances.find { |candidate| candidate.name == finding.subject.name })
        measured = measured(disturbance)
        explained, lingering = measured.partition(&:explained?)
        outliers = outliers(disturbance, lingering)
        typical = typical(disturbance)
        label = disturbance.cause.label
        Detail.build(finding: finding,
          description: description(disturbance, outliers),
          facts: [
            fact("Cause", "#{label} unreachable"), fact("Began", disturbance.from.iso8601),
            fact("Ended", disturbance.to&.iso8601 || "still going"), fact("Lasted", Words.elapsed(disturbance.seconds(window.to) * 1000)),
            fact("Planned", disturbance.planned ? [ "yes", disturbance.reason ].compact.join(" — ") : "no"),
            fact("Typical", typical && Words.elapsed(typical * 1000)), fact("Unplanned in the week to it", unplanned_week(disturbance).to_s),
            fact("Not like the others", outliers.map(&:sentence).join("; "))
          ].compact,
          evidence: [
            (explained.any? ? measured_table("What it explains", explained, outside: false) : nil),
            (lingering.any? ? measured_table("Outside it as well", lingering, outside: true) : nil),
            (disturbance.counted.any? ? counted_table(disturbance) : nil),
            earlier_table(disturbance),
            Evidence.new(type: Evidence::Type::Markers, title: "Across the fleet around it", rows: nearby(disturbance),
              note: "Deploys, restarts and health changes within #{AROUND.in_minutes.to_i} minutes either side.")
          ],
          steps: steps(disturbance, lingering, outliers),
          source: "logs", filter: LogErrors::LEVELS)
      end

      private

      # The findings measured against this disturbance — across what the
      # list reads, or the fleet when one finding is being worked up (its
      # scan is narrowed to the disturbance, which no other detector reads
      # by).
      sig { params(disturbance: Disturbance).returns(T::Array[Scan::Explained]) }
      def measured(disturbance)
        reading = scan.subject ? scan.fleet : scan
        Triage::DETECTORS.each { |detector| reading.found(detector) unless detector == self.class }
        reading.explained.select { |measured| measured.disturbance.cause == disturbance.cause && measured.disturbance.id == disturbance.id }
          .uniq { |measured| measured.finding.subject.id }
      end

      sig { params(disturbance: Disturbance, measured: T::Array[Scan::Explained]).returns(T::Array[String]) }
      def apps_of(disturbance, measured) = (disturbance.counted.keys + measured.filter_map { |row| row.finding.subject.app }).uniq.sort

      sig { params(disturbance: Disturbance, lingering: T::Array[Scan::Explained]).returns(T::Array[Outlier]) }
      def outliers(disturbance, lingering)
        seconds = disturbance.seconds(window.to)
        typical = typical(disturbance)
        found = T.let([], T::Array[Outlier])
        if !disturbance.over? && window.current?
          found << Outlier.new(sentence: "still unreachable after #{Words.elapsed(seconds * 1000)}", weight: 50)
        elsif typical ? seconds > [ typical * TYPICAL_TIMES, 60.0 ].max : seconds > LONG.to_f
          against = typical ? ", against a typical #{Words.elapsed(typical * 1000)}" : ""
          found << Outlier.new(sentence: "lasted #{Words.elapsed(seconds * 1000)}#{against}", weight: 25)
        end
        week = unplanned_week(disturbance)
        found << Outlier.new(sentence: "the #{ActiveSupport::Inflector.ordinalize(week)} unplanned outage in a week", weight: 20) if !disturbance.planned && week >= OFTEN
        if lingering.any?
          apps = lingering.filter_map { |row| row.finding.subject.app }.uniq
          found << Outlier.new(sentence: "#{apps.size == 1 ? apps.first : "#{apps.size} apps"} still failing or quiet outside it", weight: 20)
        end
        found
      end

      # The typical length of the earlier unplanned ones, when there are
      # enough of them to have a habit.
      sig { params(disturbance: Disturbance).returns(T.nilable(Float)) }
      def typical(disturbance)
        earlier = scan.disturbances.select do |other|
          other.cause == disturbance.cause && other.over? && !other.planned && other.from < disturbance.from
        end
        return nil if earlier.size < MIN_HISTORY

        lengths = earlier.map(&:seconds).sort
        middle = lengths.size / 2
        lengths.size.odd? ? T.must(lengths[middle]) : (T.must(lengths[middle - 1]) + T.must(lengths[middle])) / 2
      end

      # The unplanned ones of the same cause in the week up to this one's
      # start, this one counted.
      sig { params(disturbance: Disturbance).returns(Integer) }
      def unplanned_week(disturbance)
        scan.disturbances.count do |other|
          other.cause == disturbance.cause && !other.planned && other.from <= disturbance.from && other.from > disturbance.from - WEEK
        end
      end

      sig { params(disturbance: Disturbance).returns(String) }
      def title(disturbance)
        label = disturbance.cause.label
        lasted = Words.elapsed(disturbance.seconds(window.to) * 1000)
        return "#{label} is unreachable" if !disturbance.over? && window.current?
        return "fog took #{label} down for #{lasted}#{disturbance.reason ? " (#{disturbance.reason})" : ''}" if disturbance.planned

        "#{label} was unreachable for #{lasted}"
      end

      sig { params(disturbance: Disturbance, explained: T::Array[Scan::Explained], outliers: T::Array[Outlier]).returns(String) }
      def summary(disturbance, explained, outliers)
        stretch = "From #{disturbance.from.strftime('%b %-d %H:%M')} UTC#{disturbance.to ? " to #{T.must(disturbance.to).strftime('%H:%M')}" : ''}."
        apps = explained.filter_map { |row| row.finding.subject.app }.uniq
        said = explained.any? ? " #{Words.count(explained.size)} #{'finding'.pluralize(explained.size)} in #{apps.join(', ')} " \
                                "#{explained.size == 1 ? 'was' : 'were'} this and #{explained.size == 1 ? 'is' : 'are'} left out of the list." : ""
        counted = disturbance.counted.values.sum
        fog = counted.positive? ? " fog counted #{Words.count(counted)} #{'error'.pluralize(counted)} against it." : ""
        verdict = outliers.any? ? " Not like the others: #{outliers.map(&:sentence).join('; ')}." : " Like the ones before it."
        "#{stretch}#{said}#{fog}#{verdict}"
      end

      sig { params(disturbance: Disturbance, outliers: T::Array[Outlier]).returns(String) }
      def description(disturbance, outliers)
        label = disturbance.cause.label
        "The shared #{label} (fog-postgres) could not be reached, so every database-backed app lost its connection at once. " \
          "Errors that say so — and fell inside the outage, from #{Disturbance::LEAD.to_i} seconds before it to " \
          "#{Disturbance::GRACE.in_minutes.to_i} minutes after — are the outage's, not the apps', and are left out of the list; " \
          "fog's Flare files them under the outage too. Glass keeps its own telemetry in the same #{label}, so it saw nothing " \
          "while the outage lasted: the times are fog's. " +
          (outliers.any? ? "This one was not like the others, and that is what to look into." : "This one was like the others: nothing to do.")
      end

      sig { params(disturbance: Disturbance, lingering: T::Array[Scan::Explained], outliers: T::Array[Outlier]).returns(T::Array[String]) }
      def steps(disturbance, lingering, outliers)
        return [ "Nothing to do: an outage like the ones before it, and every app recovered when it ended." ] if outliers.empty?

        steps = T.let([], T::Array[String])
        steps << "Look at fog-postgres in fog (Settings › Database, and the container's logs) for why it is not back." unless disturbance.over?
        if lingering.any?
          steps << "Open the findings outside it as well: an app that keeps failing, or stays quiet, after #{disturbance.cause.label} " \
                   "is back did not recover — check its connection pool and retry settings, and restart it if it is stuck."
        end
        if unplanned_week(disturbance) >= OFTEN
          steps << "It keeps happening: read fog-postgres's own logs and the host's memory and disk around each outage for what they share."
        end
        steps << "Done when the outages are short and rare again, and every app recovers on its own."
        steps
      end

      sig { params(title: String, rows: T::Array[Scan::Explained], outside: T::Boolean).returns(Evidence) }
      def measured_table(title, rows, outside:)
        columns = [ column("app", "App"), column("kind", "Found as"), column("title", "Finding"), column("inside", "In it") ]
        columns << column("outside", "Outside it") if outside
        table(title, columns, rows.map do |row|
          subject = row.finding.subject
          { "app" => subject.app, "kind" => subject.kind.serialize.tr("_", " "), "title" => row.finding.title,
            "inside" => row.inside, "outside" => row.outside }
        end, note: outside ? "Lost-connection errors that also fell outside the outage, or an app that went quiet in it and was not " \
                             "heard again soon after: these are each app's own to look at." : nil)
      end

      sig { params(disturbance: Disturbance).returns(Evidence) }
      def counted_table(disturbance)
        rows = disturbance.counted.sort_by { |app, count| [ -count, app ] }.map { |app, count| { "app" => app, "errors" => count } }
        table("What fog counted", [ column("app", "App"), column("errors", "Errors") ], rows,
          note: "The lost-connection errors Flare filed under the outage instead of opening a group each.")
      end

      sig { params(disturbance: Disturbance).returns(Evidence) }
      def earlier_table(disturbance)
        earlier = scan.disturbances.select { |other| other.cause == disturbance.cause && other.from < disturbance.from }.last(8).reverse
        rows = earlier.map do |other|
          { "from" => other.from.to_f, "lasted" => other.over? ? Words.elapsed(other.seconds * 1000) : "still going",
            "planned" => other.planned ? [ "planned", other.reason ].compact.join(" — ") : "unplanned" }
        end
        table("The ones before it", [ column("from", "Began", "time"), column("lasted", "Lasted"), column("planned", "Planned") ], rows,
          note: "Within #{Disturbance::HISTORY.in_days.to_i} days: what this one is compared with.")
      end

      sig { params(disturbance: Disturbance).returns(T::Array[Row]) }
      def nearby(disturbance)
        first, last = disturbance.reach(window.to)
        Markers.within(scan.context, from: first - AROUND, to: last + AROUND, limit: 40).map do |marker|
          app = marker.app_id ? scan.context.slug(marker.app_id) : "fleet"
          { "ts" => marker.ts.to_f, "kind" => marker.kind, "title" => "#{app}: #{marker.title}", "release" => marker.release }.compact
        end
      end
    end
  end
end
