# typed: strict
# frozen_string_literal: true

module Triage
  module Detectors
    # An app running an older copy of Glass's agent than this Glass carries.
    # Apps vendor the agent (bin/sync-client), so a fix to it reaches an app
    # only when someone syncs it there — the one an app fixed by syncing can
    # still be waiting in every other. Each copy reports a digest of its own
    # source (ClientSource); one that reports another digest, or none (synced
    # before copies said which they are), is behind.
    class Client < Detector
      sig { override.returns(Kind) }
      def self.kind = Kind::Client

      sig { override.returns(T::Array[Finding]) }
      def findings
        found = processes.group_by { |process| [ process.app_id, client_of(process) ] }.filter_map do |(app_id, client), group|
          current = ClientSource.digest(client)
          next if current.nil?

          members = latest(group)
          behind = members.reject { |process| digest_of(process) == current }
          next if behind.empty?

          app = scan.context.slug(app_id)
          reported = behind.filter_map { |process| digest_of(process) }.uniq
          subject = Subject.new(kind: self.class.kind, app: app, work: nil, name: client.to_s)
          finding(subject, score: 30,
            title: "#{app} runs an older #{client}",
            summary: "#{behind.size} of #{members.size} #{'process'.pluralize(members.size)} run a copy of the agent " \
                     "#{reported.any? ? "that reports #{reported.join(', ')}" : 'synced before copies said which they are'}; " \
                     "this Glass carries #{current}. Fixes to the agent reach #{app} only when it is synced again.",
            figures: { "behind" => behind.size, "processes" => members.size, "current" => current, "reported" => reported.first })
        end
        (subject = scan.subject) ? found.select { |finding| finding.subject.id == subject.id } : found
      end

      sig { override.params(finding: Finding).returns(Detail) }
      def detail(finding)
        subject = finding.subject
        current = finding.figures["current"]
        rows = latest(processes.select { |process| scan.context.slug(process.app_id) == subject.app && client_of(process) == subject.name }).map do |process|
          { "kind" => process.kind, "host" => process.host, "release" => process.release, "digest" => digest_of(process) || "none",
            "current" => digest_of(process) == current ? "yes" : "no", "last_seen_at" => process.last_seen_at.to_f }.compact
        end
        dest = subject.name == "glass-node" ? "packages/glass" : "vendor/gems/glass"
        Detail.build(finding: finding,
          description: "Apps carry their own copy of Glass's agent at #{dest}, copied there by bin/sync-client from the " \
                       "glass repository; nothing updates it but syncing again. A copy that reports a different digest from " \
                       "the one this Glass carries was synced from an older Glass, so every fix made to the agent since — a " \
                       "crash on exit, a buffer that grew, a header it got wrong — is still waiting there. (A copy synced from " \
                       "a newer checkout than the Glass that is deployed reads as different too.)",
          facts: [ fact("App", subject.app), fact("Agent", subject.name), fact("This Glass carries", current),
                   fact("Processes behind", "#{finding.figures['behind']} of #{finding.figures['processes']}") ].compact,
          evidence: [
            table("Processes", [ column("kind", "Kind"), column("host", "Host"), column("release", "Release", "sha"),
              column("digest", "Agent digest"), column("current", "Current"), column("last_seen_at", "Last seen", "time") ], rows)
          ],
          steps: [
            "From a checkout of glass beside the app's: bin/sync-client ../#{subject.app}",
            "Commit the synced copy (#{dest}) in #{subject.app} and deploy it.",
            "Done when every process reports #{current}."
          ],
          source: "logs", filter: Query::Filter.pair("app", subject.app))
      end

      private

      # Processes reporting this close to an app's last are the ones that
      # ran together at the end; anything quiet longer before was replaced.
      TOGETHER = T.let(15.minutes, ActiveSupport::Duration)

      # The processes that reported in range.
      sig { returns(T::Array[Telemetry::AgentProcess]) }
      def processes
        @processes ||= T.let(begin
          ids = scan.app ? [ scan.context.app_id(T.must(scan.app)) ].compact : scan.context.app_ids
          Telemetry::AgentProcess.where(app_id: ids, last_seen_at: window.from..).to_a
        end, T.nilable(T::Array[Telemetry::AgentProcess]))
      end

      # What an app ran last: a process a deploy replaced earlier in the
      # range says nothing about the copy running now.
      sig { params(group: T::Array[Telemetry::AgentProcess]).returns(T::Array[Telemetry::AgentProcess]) }
      def latest(group)
        newest = group.map(&:last_seen_at).max
        newest ? group.select { |process| process.last_seen_at >= newest - TOGETHER } : []
      end

      # Copies synced before the agent said which it is send no `client`;
      # their runtime still does: Glass's agents give a bare version as
      # `agent` (other senders name themselves there, "fog-go/1"), and the
      # language beside it says which copy.
      sig { params(process: Telemetry::AgentProcess).returns(T.nilable(String)) }
      def client_of(process)
        info = runtime(process)
        return info["client"].to_s if info["client"].present?
        return unless info["agent"].to_s.match?(/\A\d+\.\d+/)

        if info["ruby"].present? then "glass-ruby"
        elsif info["node"].present? then "glass-node"
        end
      end

      sig { params(process: Telemetry::AgentProcess).returns(T.nilable(String)) }
      def digest_of(process) = runtime(process)["agent_digest"]&.to_s.presence

      sig { params(process: Telemetry::AgentProcess).returns(T::Hash[String, T.untyped]) }
      def runtime(process) = process.runtime.is_a?(Hash) ? process.runtime : {}
    end
  end
end
