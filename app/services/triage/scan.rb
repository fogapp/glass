# typed: strict
# frozen_string_literal: true

module Triage
  # One pass of Triage: who is asking, over what range, about which app —
  # and, when one finding is being worked up, about which subject. Detectors
  # ask through it, so the same table is read once however many detectors
  # want it.
  class Scan
    extend T::Sig

    Row = T.type_alias { T::Hash[String, T.untyped] }

    # A finding held against a disturbance: its rows that fell inside one of
    # the kind that causes them, or its stretches of quiet that began inside
    # one — `inside` did, `outside` did not (or outlasted it). Explained —
    # out of the list, said by the disturbance instead — when no more than
    # `allowance` did not.
    class Explained < T::Struct
      extend T::Sig

      const :finding, Finding
      const :disturbance, Disturbance
      const :inside, Float
      const :outside, Float
      # How many outside still leave it explained: a few stragglers of rows,
      # but no stretch that outlasted its disturbance.
      const :allowance, Float

      sig { returns(T::Boolean) }
      def explained? = outside <= allowance
    end

    # This many of a finding's rows outside every disturbance still leave it
    # explained: the stragglers of a reconnect, a job finishing late.
    MAX_UNEXPLAINED = 2

    sig { returns(Household) }
    attr_reader :household

    sig { returns(Query::Context) }
    attr_reader :context

    sig { returns(Window) }
    attr_reader :window

    sig { returns(T.nilable(String)) }
    attr_reader :app

    sig { returns(T.nilable(Subject)) }
    attr_reader :subject

    sig do
      params(household: Household, window: Window, app: T.nilable(String), subject: T.nilable(Subject),
        context: T.nilable(Query::Context)).void
    end
    def initialize(household:, window:, app: nil, subject: nil, context: nil)
      @household = household
      @context = T.let(context || Query::Context.new(household), Query::Context)
      @window = window
      @app = T.let(app.presence&.downcase, T.nilable(String))
      @subject = subject
      @answers = T.let({}, T::Hash[String, T::Array[Row]])
      @series = T.let({}, T::Hash[String, T::Hash[Symbol, T.untyped]])
      @functions = T.let({}, T::Hash[[ Float, Float, String ], T::Array[T::Hash[Symbol, T.untyped]]])
      @stalls = T.let(nil, T.nilable(Stalls))
      @found = T.let({}, T::Hash[T.class_of(Detector), T::Array[Finding]])
      @fleet = T.let(nil, T.nilable(Scan))
      @disturbances = T.let(nil, T.nilable(T::Array[Disturbance]))
      @explained = T.let([], T::Array[Explained])
    end

    # What a detector finds in this pass, worked out once: the list reads
    # it, and so does Detectors::Shared, which compares every app's. A
    # finding a disturbance explains is not among them (`explained` has it).
    sig { params(detector: T.class_of(Detector)).returns(T::Array[Finding]) }
    def found(detector)
      @found[detector] ||= begin
        reader = detector.new(self)
        signed = reader.findings.map do |finding|
          signature = finding.signature || reader.signature(finding)
          signature ? finding.signed(signature) : finding
        end
        signed.reject { |finding| explain(reader, finding)&.explained? }
      end
    end

    # The disturbances read for this pass: HISTORY's worth up to the end of
    # the range, oldest first — the ones before it are what Detectors::
    # Disturbances compares with.
    sig { returns(T::Array[Disturbance]) }
    def disturbances = @disturbances ||= Disturbance.until(context, to: window.to)

    # The findings `found` measured against a disturbance so far — those it
    # explained and those with too many rows outside it.
    sig { returns(T::Array[Explained]) }
    attr_reader :explained

    # The pass over the whole fleet this one is part of: itself when it is
    # one, else a scan of every app the asker may read over the same range,
    # with no subject — a problem in another app is only "the same" when
    # it is read the way the list reads it.
    sig { returns(Scan) }
    def fleet
      return self if app.nil? && subject.nil?

      @fleet ||= Scan.new(household: household, window: window, context: context)
    end

    # The moments the apps stalled, worked out once a pass: Stall reports
    # them and Regression leaves the endpoints they explain alone.
    sig { returns(Stalls) }
    def stalls = @stalls ||= Stalls.new(self)

    # The terms, scoped to the app asked about.
    sig { params(terms: T.nilable(String)).returns(String) }
    def filter(*terms) = [ app && Query::Filter.pair("app", app), *terms ].filter_map { |term| term.to_s.strip.presence }.join(" ")

    # A table answer's rows. Memoised by the question, so detectors that
    # share a reading share a statement. `between` reads a stretch of its
    # own instead of the range or the baseline: the last minutes of it, or
    # since something happened.
    sig do
      params(source: String, group_by: T::Array[String], compute: T::Array[String], filter: String, baseline: T::Boolean,
        order: T.nilable(String), limit: Integer, between: T.nilable([ Time, Time ]), metric: T.nilable(String)).returns(T::Array[Row])
    end
    def table(source:, group_by:, compute:, filter:, baseline: false, order: nil, limit: Query::Request::MAX_LIMIT, between: nil, metric: nil)
      params = request_params(source: source, shape: "table", baseline: baseline, filter: filter, between: between).merge(
        "group_by" => group_by, "compute" => compute, "order" => order, "limit" => limit, "metric" => metric
      ).compact
      rows(params)
    end

    # The baseline's rows for the groups a reading of the range found, and
    # only those. Read whole, the baseline is cut at the limit like any
    # table, and a group it ranked low would look as if it never happened
    # before. The groups are narrowed by their last field; a batch that
    # comes back full is halved until none does.
    sig do
      params(source: String, group_by: T::Array[String], compute: T::Array[String], filter: String, found: T::Array[Row])
        .returns(T::Array[Row])
    end
    def baseline(source:, group_by:, compute:, filter:, found:)
      field = T.must(group_by.last)
      values = found.filter_map { |row| row[field] }.uniq
      baseline_of(values) do |batch|
        table(source: source, group_by: group_by, compute: compute, filter: [ filter, Query::Filter.quote_any(field, batch) ].join(" ").strip,
          baseline: true)
      end
    end

    # A list answer's rows: newest first, or ranked by `order`. Memoised
    # like a table, and like one it reads a stretch of its own with
    # `between`.
    sig do
      params(source: String, filter: String, limit: Integer, order: T.nilable(String), between: T.nilable([ Time, Time ]))
        .returns(T::Array[Row])
    end
    def list(source:, filter:, limit:, order: nil, between: nil)
      params = request_params(source: source, shape: "list", baseline: false, filter: filter, between: between)
        .merge("limit" => limit, "order" => order).compact
      rows(params)
    end

    # The functions the profiler saw the most self time in, for a filter
    # over profile samples and a stretch of time. Memoised like a table.
    sig { params(from: Time, to: Time, filter: String).returns(T::Array[T::Hash[Symbol, T.untyped]]) }
    def top_functions(from, to, filter)
      @functions[[ from.to_f, to.to_f, filter ]] ||= begin
        range = Profiles::Flamegraph::Range.new(from: from, to: to, filter: filter)
        Profiles::TopFunctions.rank(Profiles::Flamegraph.new(context: context, range: range).build, limit: 10)
      end
    end

    # A timeseries answer's series, memoised like a table: when something
    # began and ended, bucket by bucket.
    sig { params(source: String, filter: String, compute: T::Array[String], group_by: T::Array[String]).returns(T::Hash[Symbol, T.untyped]) }
    def timeseries(source:, filter:, compute:, group_by: [])
      params = request_params(source: source, shape: "timeseries", baseline: false, filter: filter)
        .merge("compute" => compute, "group_by" => group_by.presence).compact
      @series[JSON.generate(params)] ||= Query::Runner.run(Query::Request.from_params(params), context)
    end

    # The question behind a chart, for the console to ask: the baseline and
    # the range together, so the change is in the picture.
    sig { params(source: String, filter: String, compute: T::Array[String], group_by: T::Array[String]).returns(Row) }
    def chart(source:, filter:, compute:, group_by: [])
      { "source" => source, "shape" => "timeseries", "from" => window.baseline_from.to_f, "to" => window.to.to_f,
        "filter" => filter, "compute" => compute, "group_by" => group_by.presence }.compact
    end

    # Every unit of work in range by app, kind and name, with the figures
    # the work detectors read. `narrow` is a detail's subject; a scan of the
    # fleet passes nothing.
    WORK_COMPUTES = T.let([
      "count", "errors", "error_rate", "sum(duration)", "p50(duration)", "p95(duration)", "avg(duration)", "avg(db)",
      "avg(db_count)", "avg(view)", "avg(ext)", "avg(gc)", "avg(app_time)", "p95(queue_ms)"
    ].freeze, T::Array[String])

    sig { params(narrow: T.nilable(String), baseline: T::Boolean).returns(T::Hash[T::Array[T.untyped], Row]) }
    def work(narrow: nil, baseline: false)
      group_by = %w[app kind name]
      rows = table(source: "transactions", group_by: group_by, compute: WORK_COMPUTES, filter: filter(narrow))
      rows = self.baseline(source: "transactions", group_by: group_by, compute: WORK_COMPUTES, filter: filter(narrow), found: rows) if baseline
      keyed(rows, group_by)
    end

    # Rows by the values of `keys`, in that order: a table's groups, to
    # look up the same group in another reading.
    sig { params(rows: T::Array[Row], keys: T::Array[String]).returns(T::Hash[T::Array[T.untyped], Row]) }
    def keyed(rows, keys) = rows.to_h { |row| [ keys.map { |key| row[key] }, row ] }

    # Whether the range's reading of work holds every unit of work in it,
    # rather than the busiest that fit under the limit.
    sig { params(narrow: T.nilable(String)).returns(T::Boolean) }
    def work_complete?(narrow: nil) = work(narrow: narrow).size < Query::Request::MAX_LIMIT

    # How a finding's rows lie against the disturbances in range whose cause
    # makes errors said its way: nil when none does, or the finding is not
    # a set of rows (Detector#occurrences).
    sig { params(reader: Detector, finding: Finding).returns(T.nilable(Explained)) }
    def explain(reader, finding)
      stretches = reader.stretches(finding)
      return explain_stretches(finding, stretches) if stretches

      text = [ finding.subject.name, finding.figures["top_error"] ].grep(String).join("\n")
      causes = disturbances.select { |disturbance| disturbance.overlaps?(window.from, window.to) && disturbance.cause.explains?(text) }
      return nil if causes.empty?

      source, filter = reader.occurrences(finding.subject)
      return nil if source.nil? || filter.nil?

      total = count_of(source, filter, [ window.from, window.to ])
      inside = causes.to_h do |disturbance|
        first, last = disturbance.reach(window.to)
        stretch = [ [ first, window.from ].max, [ last, window.to ].min ]
        [ disturbance, stretch.first < stretch.last ? count_of(source, filter, stretch) : 0.0 ]
      end
      within = [ inside.values.sum, total ].min.to_f
      most = inside.max_by(&:last)
      return nil if most.nil? || !within.positive?

      measured = Explained.new(finding: finding, disturbance: most.first, inside: within, outside: total - within,
        allowance: MAX_UNEXPLAINED.to_f)
      @explained << measured
      measured
    end
    private :explain

    # How a finding's stretches of quiet lie against the disturbances that
    # stop the apps being heard: explained when each began inside one and
    # ended soon after it; still going past one it began in, when any did
    # not end in time — an app that did not come back. nil when one began
    # outside them all: that silence is the app's own.
    sig { params(finding: Finding, stretches: T::Array[[ Time, Time ]]).returns(T.nilable(Explained)) }
    def explain_stretches(finding, stretches)
      quieting = disturbances.select { |disturbance| disturbance.cause.quiets? && disturbance.overlaps?(window.from, window.to) }
      holders = stretches.map { |from, _| quieting.find { |disturbance| disturbance.silenced?(from, window.to) } }
      return nil if stretches.empty? || holders.any?(&:nil?)

      late = stretches.zip(holders).count { |(_, to), holder| !T.must(holder).recovered?(to, window.to) }
      measured = Explained.new(finding: finding, disturbance: T.must(holders.compact.tally.max_by(&:last)).first,
        inside: (stretches.size - late).to_f, outside: late.to_f, allowance: 0.0)
      @explained << measured
      measured
    end
    private :explain_stretches

    sig { params(source: String, filter: String, between: [ Time, Time ]).returns(Float) }
    def count_of(source, filter, between)
      table(source: source, group_by: [], compute: %w[count], filter: filter, between: between).first&.fetch("count", nil).to_f
    end
    private :count_of

    sig { params(params: Row).returns(T::Array[Row]) }
    def rows(params)
      @answers[JSON.generate(params)] ||= Query::Runner.run(Query::Request.from_params(params), context).fetch(:rows)
    end
    private :rows

    sig do
      params(values: T::Array[T.untyped], read: T.proc.params(batch: T::Array[T.untyped]).returns(T::Array[Row]))
        .returns(T::Array[Row])
    end
    def baseline_of(values, &read)
      return [] if values.empty?

      rows = read.call(values)
      return rows if rows.size < Query::Request::MAX_LIMIT || values.size == 1

      values.each_slice((values.size + 1) / 2).flat_map { |batch| baseline_of(batch, &read) }
    end
    private :baseline_of

    sig { params(source: String, shape: String, baseline: T::Boolean, filter: String, between: T.nilable([ Time, Time ])).returns(Row) }
    def request_params(source:, shape:, baseline:, filter:, between: nil)
      from, to = between || (baseline ? [ window.baseline_from, window.baseline_to ] : [ window.from, window.to ])
      { "source" => source, "shape" => shape, "from" => from.to_f, "to" => to.to_f, "filter" => filter }
    end
    private :request_params
  end
end
