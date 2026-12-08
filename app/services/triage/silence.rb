# typed: strict
# frozen_string_literal: true

module Triage
  # A stretch in which nothing reported: every process that had been
  # reporting went quiet, and either others took over later (`to`) or
  # nothing has yet. Read off the processes' own heartbeats — when each was
  # first and last heard from — so it needs no table of outages to keep.
  class Silence < T::Struct
    extend T::Sig

    # When the processes that went quiet were first heard from.
    const :began, Time
    # The last report before it.
    const :from, Time
    # The first report after it; nil while it lasts.
    const :to, T.nilable(Time)
    # The processes that were reporting when it began.
    const :processes, T::Array[Telemetry::AgentProcess]

    # A deploy replaces processes within seconds and a restart within a
    # minute; quiet for longer than this is an app that was down.
    MIN_GAP = T.let(2.minutes, ActiveSupport::Duration)
    # What ran for less than this before going quiet is a task that
    # finished — a cron, a one-off — not a service that stopped.
    MIN_RUN = T.let(15.minutes, ActiveSupport::Duration)
    # Processes last heard from within this long of the last report went
    # quiet with it.
    TOGETHER = T.let(1.minute, ActiveSupport::Duration)

    sig { returns(T::Boolean) }
    def over? = !to.nil?

    sig { params(now: Time).returns(Float) }
    def seconds(now = Time.now.utc) = (to || now) - from

    # Whether what went quiet had run long enough to be a service, rather
    # than a task that ran and finished.
    sig { returns(T::Boolean) }
    def service? = from - began >= MIN_RUN.to_i

    # How far apart the processes' last reports were: seconds for a whole
    # app stopped at once, longer for processes that died one by one.
    sig { returns(Float) }
    def spread = processes.empty? ? 0.0 : from - processes.map { |process| process.last_seen_at.to_time }.min

    # The silences among `processes` (one app's, or one kind of them),
    # oldest first. The one still going, if any, is last — and is listed
    # however briefly its processes ran (`service?` says which): an app
    # that starts and dies is not a task that finished.
    sig { params(processes: T::Array[Telemetry::AgentProcess]).returns(T::Array[Silence]) }
    def self.among(processes)
      silences = T.let([], T::Array[Silence])
      run = T.let([], T::Array[Telemetry::AgentProcess])
      reach = T.let(nil, T.nilable(Time))
      processes.sort_by(&:first_seen_at).each do |process|
        first = process.first_seen_at.to_time
        if reach && first > reach + MIN_GAP.to_i
          silences << ending(run, reach, to: first)
          run = []
          reach = nil
        end
        run << process
        reach = [ reach, process.last_seen_at.to_time ].compact.max
      end
      silences << ending(run, reach, to: nil) if reach && run.none?(&:live?)
      silences.select { |silence| silence.service? || !silence.over? }
    end

    sig { params(run: T::Array[Telemetry::AgentProcess], reach: Time, to: T.nilable(Time)).returns(Silence) }
    def self.ending(run, reach, to:)
      new(began: T.must(run.first).first_seen_at.to_time, from: reach, to: to, processes: run.select { |process| process.last_seen_at >= reach - TOGETHER.to_i })
    end
    private_class_method :ending
  end
end
