# typed: strict
# frozen_string_literal: true

module Triage
  module Detectors
    # An app whose latest deploy failed: it is running an older release than
    # the one meant to replace it, until someone fixes what stopped it. fog
    # says so (Fog::Sync's markers), and for the newest failure the line it
    # died on — which is what makes the same failure in another app's deploy
    # the same problem.
    class Deploys < Detector
      # How a failure with no line of its own is named.
      UNSAID = "failed"

      sig { override.returns(Kind) }
      def self.kind = Kind::Deploy

      sig { override.returns(T::Array[Finding]) }
      def findings
        found = deploys.group_by(&:app_id).filter_map do |app_id, markers|
          failed = markers.reverse.take_while { |marker| failed?(marker) }
          latest = failed.first
          next if latest.nil?

          app = scan.context.slug(app_id)
          line = failure(latest)
          subject = Subject.new(kind: self.class.kind, app: app, work: nil, name: line || UNSAID)
          diagnosis = latest.attrs["diagnosis"].to_s.presence
          finding(subject, score: 60 + 5 * [ failed.size - 1, 3 ].min,
            title: "#{app}'s deploy failed",
            summary: "#{failed.size > 1 ? "#{failed.size} deploys in a row failed; the last" : 'Deploy'} " \
                     "##{latest.attrs['rev']} failed at #{latest.ts.utc.iso8601}" \
                     "#{line ? " on “#{Words.clip(line, 120)}”" : ''}#{diagnosis ? ". fog: #{diagnosis}" : ''}.",
            figures: { "rev" => latest.attrs["rev"], "failed_at" => latest.ts.to_f, "failures" => failed.size, "line" => line,
                       "diagnosis" => diagnosis })
        end
        (subject = scan.subject) ? found.select { |finding| finding.subject.id == subject.id } : found
      end

      sig { override.params(finding: Finding).returns(Detail) }
      def detail(finding)
        subject = finding.subject
        at = Time.at(finding.figures["failed_at"].to_f).utc
        filter = "#{Query::Filter.pair('app', subject.app)} level:error,fatal"
        Detail.build(finding: finding,
          description: "fog built and released this app and something stopped it, so the release before it is " \
                       "still the one running and every change since waits behind it. The line is the first of the " \
                       "failures fog's log of the deploy ends on — read the whole log on the app's page in fog. A failure " \
                       "in the release phase is the app's own code running (migrations, a release task), so its own " \
                       "lines from just then are below too.",
          facts: [ fact("App", subject.app), fact("Revision", "##{finding.figures['rev']}"), fact("Failed at", at.iso8601),
                   fact("Failed in a row", finding.figures["failures"]), fact("Line", finding.figures["line"]),
                   fact("fog's diagnosis", finding.figures["diagnosis"]) ].compact,
          evidence: [
            logs("What the app logged around it", filter, between: [ at - 15.minutes, at + 5.minutes ]),
            markers(subject.app)
          ],
          steps: [
            "Read the deploy's log on the app's page in fog: the line above is where it ended.",
            "Reproduce the step that failed — the build, or the release command — from the same revision.",
            "Fix it and deploy again. Done when the next deploy succeeds."
          ],
          source: "logs", filter: filter)
      end

      sig { override.params(finding: Finding).returns(T.nilable(Signature)) }
      def signature(finding)
        line = finding.figures["line"]
        line.is_a?(String) ? Signature.of(Signature::Family::Deploy, line) : nil
      end

      # fog's deploys of the apps in scope, oldest first.
      sig { returns(T::Array[Telemetry::Marker]) }
      def deploys
        @deploys ||= T.let(
          Markers.within(scan.context, from: window.from, to: window.to, limit: 500, app: scan.app, kinds: %w[deploy incident])
            .select { |marker| marker.app_id && marker.attrs.is_a?(Hash) && marker.attrs["fog"] == "deploy" }.reverse,
          T.nilable(T::Array[Telemetry::Marker])
        )
      end

      sig { params(marker: Telemetry::Marker).returns(T::Boolean) }
      def failed?(marker) = marker.attrs["status"].to_s == "failed"

      sig { params(marker: Telemetry::Marker).returns(T.nilable(String)) }
      def failure(marker) = marker.attrs["failure"].to_s.squish.presence
    end
  end
end
