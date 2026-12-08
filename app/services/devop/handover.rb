# typed: strict
# frozen_string_literal: true

module Devop
  # Handing something to Devop to investigate — an error-level log line
  # (LogReport), a Triage finding (TriageReport) — reading back what Devop
  # made of it, and withdrawing it. Glass keeps nothing: the thing is found
  # again through the read path each time (so what a person may hand over
  # is what they may read), its key is worked out from it, and Devop holds
  # the rest.
  module Handover
    extend T::Sig

    # No such line, for this household, at that moment.
    class NotFound < StandardError; end
    # The line is there, and it cannot be handed over.
    class Refused < StandardError; end

    # A line, the key Devop knows it by, and what Devop has on it.
    # `submission` is nil for a line never handed over — and always when
    # Devop is not connected.
    class Answer < T::Struct
      const :connected, T::Boolean
      const :key, String
      const :submission, T.nilable(Client::Status)
    end

    # Either side of the moment asked for: a timestamp survives the trip to
    # the console and back, but not always to the last microsecond.
    SLACK = 0.001

    sig { returns(T::Boolean) }
    def self.connected? = !Client.from_env.nil?

    sig { params(context: Query::Context, app: String, ts: Float, mark: T.nilable(String), client: T.nilable(Client)).returns(Answer) }
    def self.status(context, app:, ts:, mark: nil, client: Client.from_env)
      asked(report(context, app, ts, mark).key, client)
    end

    sig { params(context: Query::Context, app: String, ts: Float, by: User, mark: T.nilable(String), client: T.nilable(Client)).returns(Answer) }
    def self.submit(context, app:, ts:, by:, mark: nil, client: Client.from_env)
      report = report(context, app, ts, mark)
      handed(report.key, report.body, what: "a log line from #{app}", by: by, client: client)
    end

    sig { params(context: Query::Context, app: String, ts: Float, by: User, mark: T.nilable(String), client: T.nilable(Client)).returns(Answer) }
    def self.withdraw(context, app:, ts:, by:, mark: nil, client: Client.from_env)
      taken_back(report(context, app, ts, mark).key, what: "a log line from #{app}", by: by, client: client)
    end

    # A Triage finding: what Devop has on it — the issue Devop keeps for it
    # when Devop found it itself (state `watched`), else what was handed
    # over. Named by its id alone: the key is the id's.
    sig { params(subject: Triage::Subject, client: T.nilable(Client)).returns(Answer) }
    def self.finding_status(subject, client: Client.from_env) = asked(TriageReport.key(subject.id), client)

    # Only a finding that stands out over the range the person is looking at.
    sig { params(household: Household, window: Triage::Window, subject: Triage::Subject, by: User, client: T.nilable(Client)).returns(Answer) }
    def self.submit_finding(household, window:, subject:, by:, client: Client.from_env)
      detail = Triage.detail(household, window: window, subject: subject)
      raise NotFound, "It no longer stands out over this range — fixed, quiet, or outside it" if detail.nil?

      report = TriageReport.new(detail, window)
      handed(report.key, report.body, what: "a Triage finding (#{report.title.truncate(120)})", by: by, client: client)
    end

    sig { params(subject: Triage::Subject, by: User, client: T.nilable(Client)).returns(Answer) }
    def self.withdraw_finding(subject, by:, client: Client.from_env)
      taken_back(TriageReport.key(subject.id), what: "a Triage finding", by: by, client: client)
    end

    sig { params(key: String, client: T.nilable(Client)).returns(Answer) }
    def self.asked(key, client) = Answer.new(connected: !client.nil?, key: key, submission: client&.status(key))
    private_class_method :asked

    sig { params(key: String, body: T::Hash[Symbol, T.untyped], what: String, by: User, client: T.nilable(Client)).returns(Answer) }
    def self.handed(key, body, what:, by:, client:)
      submission = connected!(client).submit(key, body)
      Activity.record(source: "devop", event: "devop.submitted", household_id: by.household_id,
        summary: "#{by.name} handed #{what} to Devop to investigate", payload: { key: key })
      Answer.new(connected: true, key: key, submission: submission)
    end
    private_class_method :handed

    sig { params(key: String, what: String, by: User, client: T.nilable(Client)).returns(Answer) }
    def self.taken_back(key, what:, by:, client:)
      submission = connected!(client).withdraw(key)
      Activity.record(source: "devop", event: "devop.withdrawn", household_id: by.household_id,
        summary: "#{by.name} withdrew #{what} that Devop had been handed", payload: { key: key })
      Answer.new(connected: true, key: key, submission: submission)
    end
    private_class_method :taken_back

    sig { params(client: T.nilable(Client)).returns(Client) }
    def self.connected!(client)
      client || raise(Refused, "Devop is not connected — connect it on Glass's Integrations tab in fog")
    end
    private_class_method :connected!

    sig { params(context: Query::Context, app: String, ts: Float, mark: T.nilable(String)).returns(LogReport) }
    def self.report(context, app, ts, mark)
      line = find(context, app, ts, mark)
      raise Refused, "Only an error or fatal line can be handed to Devop" unless LogReport.error?(line)

      LogReport.new(context, line)
    end
    private_class_method :report

    # The line this app logged at that moment. Lines written in the same
    # microsecond are told apart by `mark` (LogReport.mark of the message);
    # without one, or when none matches, it is the row with that very
    # timestamp, else the nearest within the slack. "That very timestamp" is
    # the same microsecond, not the same float: a time read back as float8
    # from Postgres and one from Time#to_f can differ in the last bit.
    sig { params(context: Query::Context, app: String, ts: Float, mark: T.nilable(String)).returns(LogReport::Row) }
    def self.find(context, app, ts, mark)
      raise NotFound, "No such app" if context.app_id(app).nil?

      request = Query::Request.from_params("source" => "logs", "shape" => "list", "from" => ts - SLACK, "to" => ts + SLACK,
        "filter" => Query::Filter.pair("app", app), "limit" => 50)
      rows = Query::Runner.run(request, context).fetch(:rows)
      usec = (ts * 1_000_000).round
      at = rows.select { |row| (row["ts"].to_f * 1_000_000).round == usec }
      (mark && at.find { |row| LogReport.mark(row["message"].to_s) == mark }) || at.first ||
        rows.min_by { |row| (row["ts"].to_f - ts).abs } || raise(NotFound, "That log line is no longer kept")
    end
    private_class_method :find
  end
end
