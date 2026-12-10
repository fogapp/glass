# typed: strict
# frozen_string_literal: true

module Triage
  # A stretch when something the apps stand on was broken: the errors they
  # report inside it, of the kind it causes, are its, not theirs. Read off
  # markers, not kept — like a Silence, a disturbance is what the record
  # already says, put together.
  #
  # The one cause today is fog's shared Postgres going away (Fog::Outages
  # marks what fog's watcher recorded). Every database-backed app reports the
  # lost connection at once; Scan#found takes a finding made only of those
  # errors out of the list, Detectors::Disturbances says the outage once in
  # their place, and loudly only when it was not like the others. A new
  # cause is a Cause, the errors it explains, and where its stretches are
  # read from.
  class Disturbance < T::Struct
    extend T::Sig

    # One cause today; the enum is where the next one (a broker, a shared
    # cache) goes.
    class Cause < T::Enum # rubocop:disable Sorbet/MultipleTEnumValues
      include ApplicationEnum
      enums do
        Postgres = new("postgres")
      end

      extend T::Sig

      # What it is called in a sentence.
      sig { returns(String) }
      def label
        case self
        when Postgres then "Postgres"
        else T.absurd(self)
        end
      end

      # Whether it stops the apps being heard: Glass keeps what they send in
      # the same Postgres, and an app it takes down with it (a failing
      # health check, a crash on a lost connection) is restarted. A silence
      # inside it is its.
      sig { returns(T::Boolean) }
      def quiets?
        case self
        when Postgres then true
        else T.absurd(self)
        end
      end

      # Whether an error said this way is what the cause makes every app
      # say: for Postgres, the connection lost — never the server answering
      # and refusing (out of slots, a bad password, no such database), which
      # is a problem whether or not anything restarted.
      sig { params(text: String).returns(T::Boolean) }
      def explains?(text)
        case self
        when Postgres then LOST_POSTGRES.match?(text) && !REFUSED_POSTGRES.match?(text)
        else T.absurd(self)
        end
      end
    end

    # The words of a lost connection to Postgres: the exception classes, and
    # the server's and libpq's own words for clients that raise something
    # else. Kept in step with fog's internal/flare/dbconn.go, so Flare and
    # Triage count the same errors against an outage.
    LOST_POSTGRES = T.let(Regexp.union(
      /PG::(ConnectionBad|UnableToSend|AdminShutdown|CannotConnectNow)\b/i,
      /ActiveRecord::(ConnectionNotEstablished|ConnectionFailed|DatabaseConnectionError)\b/i,
      /the database system is (shutting down|starting up|not yet accepting connections|in recovery mode)/i,
      /terminating connection due to administrator command/i,
      /server closed the connection unexpectedly/i,
      /issue connecting with your hostname: fog-postgres/i,
      /could not translate host name "fog-postgres"/i,
      /connection to server at "[^"]*", port 5432 failed: (Connection refused|No route to host|timeout expired)/i
    ), Regexp)

    REFUSED_POSTGRES = T.let(Regexp.union(
      /remaining connection slots are reserved/i, /too many connections/i, /password authentication failed/i,
      /no pg_hba\.conf entry/i, /database "[^"]*" does not exist/i, /role "[^"]*" does not exist/i, /permission denied/i
    ), Regexp)

    # fog's own reach for an outage (internal/pgwatch): apps see the cluster
    # go a few seconds before the watcher looks, and keep failing to
    # reconnect, and finishing jobs that lost it, for a while after.
    LEAD = T.let(30.seconds, ActiveSupport::Duration)
    GRACE = T.let(2.minutes, ActiveSupport::Duration)
    # How long after its reach an app it took down may take to report
    # again: fog's restart, the app's boot, the agent's first batch.
    RECOVERY = T.let(5.minutes, ActiveSupport::Duration)
    # How far back disturbances are read: the earlier ones are what a
    # disturbance is compared with.
    HISTORY = T.let(90.days, ActiveSupport::Duration)

    const :cause, Cause
    # The record's own id for it (fog's outage id).
    const :id, String
    const :from, Time
    # nil while it lasts.
    const :to, T.nilable(Time)
    # Whether whoever runs the thing brought it about (fog recreating the
    # container, a major upgrade) — and why.
    const :planned, T::Boolean
    const :reason, T.nilable(String)
    # What the source counted against it already, by app (fog: the errors
    # Flare filed under the outage instead of opening a group each).
    const :counted, T::Hash[String, Integer], default: {}

    # The disturbances of the context's fleet from HISTORY before `to`,
    # oldest first.
    sig { params(context: Query::Context, to: Time).returns(T::Array[Disturbance]) }
    def self.until(context, to:)
      markers = Markers.within(context, from: to - HISTORY, to: to, limit: 1000, fog: "postgres")
      markers.group_by { |marker| marker.attrs["outage"].to_s }.filter_map do |id, pair|
        down = pair.find { |marker| marker.attrs["state"] == "down" }
        up = pair.find { |marker| marker.attrs["state"] == "up" }
        began = down&.ts || parse(up&.attrs&.dig("started_at"))
        latest = up || down
        next if id.empty? || began.nil? || latest.nil?

        attrs = latest.attrs
        counted = attrs["errors"].is_a?(Hash) ? attrs["errors"].select { |_, count| count.is_a?(Integer) } : {}
        new(cause: Cause::Postgres, id: id, from: began.utc, to: up&.ts&.utc, planned: attrs["planned"] == true,
          reason: attrs["reason"].presence, counted: counted)
      end.sort_by(&:from)
    end

    sig { params(value: T.untyped).returns(T.nilable(Time)) }
    def self.parse(value)
      value.is_a?(String) ? Time.iso8601(value) : nil
    rescue ArgumentError
      nil
    end
    private_class_method :parse

    sig { returns(T::Boolean) }
    def over? = !to.nil?

    sig { params(now: Time).returns(Float) }
    def seconds(now = Time.now.utc) = (to || now) - from

    # The stretch an error of its kind is counted against it: LEAD before
    # it began to GRACE after it ended, or to `now` while it lasts.
    sig { params(now: Time).returns([ Time, Time ]) }
    def reach(now = Time.now.utc) = [ from - LEAD, to ? T.must(to) + GRACE : now ]

    # Whether a silence from `from` began inside it — and so is its, if it
    # ended by `recovered?`.
    sig { params(from: Time, now: Time).returns(T::Boolean) }
    def silenced?(from, now)
      first, last = reach(now)
      from >= first && from <= last
    end

    # Whether what it silenced was heard again soon enough after it.
    sig { params(to: Time, now: Time).returns(T::Boolean) }
    def recovered?(to, now) = over? && to <= reach(now).last + RECOVERY

    sig { params(from: Time, to: Time).returns(T::Boolean) }
    def overlaps?(from, to)
      first, last = reach(to)
      first < to && last > from
    end

    # What a finding about it is called: when it began.
    sig { returns(String) }
    def name = "#{cause.serialize}@#{from.utc.iso8601}"
  end
end
