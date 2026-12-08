# typed: strict
# frozen_string_literal: true

module Ingest
  module Otlp
    # An OTLP ExportMetricsServiceRequest (decoded from protobuf by Wire, or
    # parsed from OTLP/JSON) → per sending process, a Window of metric
    # records (docs/ingest-standards.md says what becomes what).
    #
    # A resource is a process: its service.name is the process kind, its
    # host.name the host, its service.version the release — what the
    # Fleet page and the deploy markers read. Of its attributes, only the
    # few in RESOURCE_TAGS also tag the series: the rest (an instance id, a
    # pid, the SDK's version) would make a new series of every restart.
    module Metrics
      extend T::Sig

      RESOURCE_TAGS = T.let(%w[service.name host.name container.name deployment.environment.name
                               deployment.environment].freeze, T::Array[String])
      DELTA = 1
      CUMULATIVE = 2
      NO_RECORDED_VALUE = 1
      LN2 = T.let(Math.log(2.0), Float)

      # One sending process and what it sent.
      class Sender < T::Struct
        const :header, Batch::Header
        const :window, Window
      end

      class Result < T::Struct
        const :senders, T::Array[Sender]
        # Data points that could not be read: no value, no usable name.
        const :rejected, Integer
      end

      # One metric of one resource, while it is read.
      class Scope < T::Struct
        const :app_id, Integer
        const :identity, Integer
        const :resource_tags, T::Hash[String, String]
        const :window, Window
        const :at, Float
      end

      Doc = T.type_alias { T::Hash[String, T.untyped] }

      @snake = T.let({}, T::Hash[String, String])

      sig { params(doc: Doc, app_id: Integer, remote: String, now: Time).returns(Result) }
      def self.read(doc, app_id:, remote:, now:)
        senders = T.let({}, T::Hash[T.untyped, Sender])
        rejected = 0
        list(doc, "resourceMetrics").each do |resource_metrics|
          resource = attributes(list(obj(resource_metrics, "resource"), "attributes"))
          header = header_for(resource, remote)
          sender = senders[[ header.kind, header.host, header.pid ]] ||= Sender.new(header: header, window: Window.new)
          scope = Scope.new(app_id: app_id, identity: resource.sort.hash, resource_tags: resource.select { |name, _| RESOURCE_TAGS.include?(name) },
            window: sender.window, at: now.to_f)

          list(resource_metrics, "scopeMetrics").each do |scope_metrics|
            list(scope_metrics, "metrics").each { |metric| rejected += read_metric(metric, scope) }
          end
        end
        Result.new(senders: senders.values, rejected: rejected)
      end

      # The points of one metric into the window; answers how many were rejected.
      sig { params(metric: T.untyped, scope: Scope).returns(Integer) }
      def self.read_metric(metric, scope)
        return 0 unless metric.is_a?(Hash)

        name = Window.metric_name(field(metric, "name"))
        unit = Coerce.str(field(metric, "unit"), max: 20)
        unit = nil if unit == "1"
        kinds = %w[gauge sum histogram exponentialHistogram summary]
        kind = kinds.find { |candidate| field(metric, candidate).is_a?(Hash) }
        return 0 if kind.nil?

        data = obj(metric, kind)
        points = list(data, "dataPoints").grep(Hash)
        return points.size if name.nil?

        temporality = int(field(data, "aggregationTemporality"))
        points.count do |point|
          next false if (int(field(point, "flags")) || 0).anybits?(NO_RECORDED_VALUE)

          tags = Coerce.tags(attributes(list(point, "attributes")).merge(scope.resource_tags) { |_, own, _| own })
          ok =
            case kind
            when "gauge" then gauge(scope, name, unit, tags, point)
            when "sum" then sum(scope, name, unit, tags, point, temporality, field(data, "isMonotonic") == true)
            when "histogram", "exponentialHistogram" then histogram(scope, name, unit, tags, point, temporality, kind)
            else summary(scope, name, unit, tags, point)
            end
          !ok
        end
      end
      private_class_method :read_metric

      sig do
        params(scope: Scope, name: String, unit: T.nilable(String), tags: T::Hash[String, String], point: Doc)
          .returns(T::Boolean)
      end
      def self.gauge(scope, name, unit, tags, point)
        value = number_value(point)
        return false if value.nil?

        scope.window.gauge(name: name, tags: tags, at: at(point, scope), value: value, unit: unit)
        true
      end
      private_class_method :gauge

      # A monotonic sum is a counter; one that goes up and down is a level,
      # unless it was sent as deltas — then each one is still an increment.
      sig do
        params(scope: Scope, name: String, unit: T.nilable(String), tags: T::Hash[String, String], point: Doc,
               temporality: T.nilable(Integer), monotonic: T::Boolean).returns(T::Boolean)
      end
      def self.sum(scope, name, unit, tags, point, temporality, monotonic)
        value = number_value(point)
        return false if value.nil?

        at = at(point, scope)
        if temporality == CUMULATIVE && !monotonic
          scope.window.gauge(name: name, tags: tags, at: at, value: value, unit: unit)
        elsif temporality == CUMULATIVE
          increment = Cumulative.delta([ scope.app_id, scope.identity, name, tags.sort ],
            start: nanos(point, "startTimeUnixNano"), at: at, total: value)
          scope.window.counter(name: name, tags: tags, at: at, value: increment, unit: unit) if increment.is_a?(Float)
        else
          scope.window.counter(name: name, tags: tags, at: at, value: value, unit: unit)
        end
        true
      end
      private_class_method :sum

      sig do
        params(scope: Scope, name: String, unit: T.nilable(String), tags: T::Hash[String, String], point: Doc,
               temporality: T.nilable(Integer), kind: String).returns(T::Boolean)
      end
      def self.histogram(scope, name, unit, tags, point, temporality, kind)
        total = kind == "histogram" ? explicit_totals(point) : exponential_totals(point)
        return false if total.nil?

        at = at(point, scope)
        min = float(field(point, "min"))
        max = float(field(point, "max"))
        if temporality == CUMULATIVE
          change = Cumulative.delta([ scope.app_id, scope.identity, name, tags.sort ],
            start: nanos(point, "startTimeUnixNano"), at: at, total: total)
          return true unless change.is_a?(Cumulative::Histogram)

          # A cumulative min and max are over the series' whole life, not
          # this window's.
          total = change
          min = max = nil
        end
        return true if total.count.zero?

        scope.window.dist(name: name, tags: tags, at: at, n: total.count, sum: total.sum, min: min, max: max,
          sketch: sketch(total, min: min, max: max), unit: unit)
        true
      end
      private_class_method :histogram

      # A summary's quantiles are already computed: each is kept as a level
      # tagged with its quantile. They cannot be merged into a distribution.
      sig do
        params(scope: Scope, name: String, unit: T.nilable(String), tags: T::Hash[String, String], point: Doc)
          .returns(T::Boolean)
      end
      def self.summary(scope, name, unit, tags, point)
        at = at(point, scope)
        kept = list(point, "quantileValues").filter_map do |entry|
          quantile = float(field(entry, "quantile"))
          value = float(field(entry, "value"))
          next if quantile.nil? || value.nil?

          scope.window.gauge(name: name, tags: tags.merge("quantile" => quantile.to_s), at: at, value: value, unit: unit)
        end
        kept.any?
      end
      private_class_method :summary

      # Explicit bounds: bucket i holds values in (bounds[i-1], bounds[i]].
      sig { params(point: Doc).returns(T.nilable(Cumulative::Histogram)) }
      def self.explicit_totals(point)
        count = int(field(point, "count"))
        return nil if count.nil?

        raw = list(point, "explicitBounds").map { |bound| float(bound) }
        bounds = raw.compact
        return nil if bounds.size != raw.size

        counts = list(point, "bucketCounts").map { |value| int(value) || 0 }
        buckets = counts.each_with_index.to_h { |value, index| [ index, value ] }.select { |_, value| value.positive? }
        Cumulative::Histogram.new(layout: bounds, count: count, sum: float(field(point, "sum")) || 0.0,
          buckets: buckets)
      end
      private_class_method :explicit_totals

      # Exponential: bucket index i holds values in (base^i, base^(i+1)],
      # base = 2^(2^-scale). Zero and negative values have no bucket here —
      # like Glass's own sketch, they count as zero.
      sig { params(point: Doc).returns(T.nilable(Cumulative::Histogram)) }
      def self.exponential_totals(point)
        count = int(field(point, "count"))
        scale = signed(field(point, "scale")) || 0
        return nil if count.nil? || !scale.between?(-10, 20)

        positive = obj(point, "positive")
        offset = signed(field(positive, "offset")) || 0
        buckets = {}
        list(positive, "bucketCounts").each_with_index do |value, index|
          number = int(value) || 0
          buckets[offset + index] = number if number.positive?
        end
        Cumulative::Histogram.new(layout: scale, count: count, sum: float(field(point, "sum")) || 0.0,
          buckets: buckets)
      end
      private_class_method :exponential_totals

      # Each bucket's count placed at a value that stands for it, in Glass's
      # sketch. Percentiles read from it are as fine as the sender's buckets.
      sig { params(total: Cumulative::Histogram, min: T.nilable(Float), max: T.nilable(Float)).returns(Telemetry::Sketch) }
      def self.sketch(total, min:, max:)
        sketch = Telemetry::Sketch.new
        layout = total.layout
        total.buckets.each do |index, count|
          value = layout.is_a?(Integer) ? exponential_value(layout, index) : explicit_value(layout, index, min, max)
          sketch.add(value, count) if value&.finite?
        end
        sketch
      end
      private_class_method :sketch

      sig do
        params(bounds: T::Array[Float], index: Integer, min: T.nilable(Float), max: T.nilable(Float)).returns(T.nilable(Float))
      end
      def self.explicit_value(bounds, index, min, max)
        return min || max if bounds.empty?

        low = index.positive? ? bounds[index - 1] : nil
        high = bounds[index]
        if low && high then (low + high) / 2.0
        elsif high then min && min <= high ? (min + high) / 2.0 : high
        elsif low then max && max > low ? (low + max) / 2.0 : low
        end
      end
      private_class_method :explicit_value

      sig { params(scale: Integer, index: Integer).returns(Float) }
      def self.exponential_value(scale, index)
        step = LN2 * (2.0**-scale)
        # The midpoint, in relative terms, of (base^i, base^(i+1)].
        Math.exp(step * index) * (1.0 + Math.exp(step)) / 2.0
      end
      private_class_method :exponential_value

      sig { params(resource: T::Hash[String, String], remote: String).returns(Batch::Header) }
      def self.header_for(resource, remote)
        Batch::Header.new(
          kind: Coerce.str(resource["service.name"], max: 40) || "otlp",
          host: Coerce.str(resource["host.name"], max: 120) || remote,
          pid: Coerce.int(int(resource["process.pid"])) || 0,
          release: Coerce.str(resource["service.version"], max: 80),
          started_at: nil,
          runtime: {
            "client" => resource["telemetry.sdk.name"] || "otlp", "agent" => resource["telemetry.sdk.version"],
            "language" => resource["telemetry.sdk.language"]
          }.compact,
          dropped: {}
        )
      end
      private_class_method :header_for

      # --- reading either encoding ------------------------------------------

      # A field by its OTLP/JSON name, or by the proto name some encoders
      # still write (resource_metrics for resourceMetrics).
      sig { params(doc: T.untyped, name: String).returns(T.untyped) }
      def self.field(doc, name)
        return nil unless doc.is_a?(Hash)
        return doc[name] if doc.key?(name)

        doc[@snake[name] ||= name.gsub(/([A-Z])/) { "_#{T.must(Regexp.last_match(1)).downcase}" }]
      end
      private_class_method :field

      sig { params(doc: T.untyped, name: String).returns(T::Array[T.untyped]) }
      def self.list(doc, name)
        value = field(doc, name)
        value.is_a?(Array) ? value : []
      end
      private_class_method :list

      sig { params(doc: T.untyped, name: String).returns(T::Hash[String, T.untyped]) }
      def self.obj(doc, name)
        value = field(doc, name)
        value.is_a?(Hash) ? value : {}
      end
      private_class_method :obj

      # KeyValue list → string → string; arrays and maps are not tags.
      sig { params(list: T::Array[T.untyped]).returns(T::Hash[String, String]) }
      def self.attributes(list)
        list.each_with_object({}) do |entry, out|
          key = Coerce.str(field(entry, "key"), max: Coerce::MAX_ATTR_KEY)
          value = obj(entry, "value")
          raw = %w[stringValue intValue doubleValue boolValue].lazy.map { |name| field(value, name) }.find { |item| !item.nil? }
          text = Coerce.str(raw == true || raw == false ? raw.to_s : raw, max: Coerce::MAX_TAG_VALUE)
          out[key] = text if key && text
        end
      end
      private_class_method :attributes

      sig { params(point: Doc).returns(T.nilable(Float)) }
      def self.number_value(point)
        double = float(field(point, "asDouble"))
        return double if double

        integer = signed(field(point, "asInt"))
        integer&.to_f
      end
      private_class_method :number_value

      sig { params(point: Doc, scope: Scope).returns(Float) }
      def self.at(point, scope)
        nanos = nanos(point, "timeUnixNano")
        nanos.positive? ? nanos / 1e9 : scope.at
      end
      private_class_method :at

      sig { params(point: Doc, name: String).returns(Integer) }
      def self.nanos(point, name) = int(field(point, name)) || 0
      private_class_method :nanos

      # Protobuf hands over numbers; OTLP/JSON writes 64-bit ones as strings.
      sig { params(value: T.untyped).returns(T.nilable(Integer)) }
      def self.int(value)
        number = signed(value)
        number&.negative? ? nil : number
      end
      private_class_method :int

      sig { params(value: T.untyped).returns(T.nilable(Integer)) }
      def self.signed(value)
        case value
        when Integer then value
        when Float then value.finite? ? value.to_i : nil
        when String then value.match?(/\A-?\d+\z/) ? value.to_i : nil
        end
      end
      private_class_method :signed

      sig { params(value: T.untyped).returns(T.nilable(Float)) }
      def self.float(value)
        number = value.is_a?(String) && value.match?(/\A-?\d+(\.\d+)?([eE][-+]?\d+)?\z/) ? value.to_f : value
        Coerce.float(number)
      end
      private_class_method :float
    end
  end
end
