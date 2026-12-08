# typed: strict
# frozen_string_literal: true

module Ingest
  # Points from a sender that does not aggregate — an InfluxDB line, an OTLP
  # data point — folded into what a Glass agent would have sent: one `metric`
  # record per (name, tags, kind) per ten-second window
  # (docs/ingest-protocol.md, `metric`). The records then go through the
  # same builders, the same series dictionary and the same writer as every
  # agent's, so a foreign metric is stored, rolled up and charted like any
  # other.
  class Window
    extend T::Sig

    SECONDS = 10
    NAME_FORMAT = Records::Metric::NAME_FORMAT

    Key = T.type_alias { [ String, String, T::Array[[ String, String ]], Integer ] }

    # One window's running summary of one series.
    class Fold < T::Struct
      const :name, String
      const :kind, String
      const :unit, T.nilable(String)
      const :tags, T::Hash[String, String]
      const :start, Integer
      prop :n, Integer, default: 0
      prop :sum, Float, default: 0.0
      prop :min, T.nilable(Float)
      prop :max, T.nilable(Float)
      prop :last, T.nilable(Float)
      prop :last_at, Float, default: -Float::INFINITY
      prop :sketch, T.nilable(Telemetry::Sketch)
    end

    # A metric name Glass will keep, from whatever the sender called it:
    # anything outside the name alphabet becomes `_`, and a name must start
    # with a letter. Nil when nothing is left.
    sig { params(raw: T.untyped).returns(T.nilable(String)) }
    def self.metric_name(raw)
      text = Coerce.str(raw, max: 200)
      return nil if text.nil?

      name = text.gsub(/[^a-zA-Z0-9_.:\-]/, "_")
      name = "m_#{name}" unless name.match?(/\A[a-zA-Z]/)
      name = name[0, 120].to_s
      NAME_FORMAT.match?(name) ? name : nil
    end

    sig { void }
    def initialize
      @folds = T.let({}, T::Hash[Key, Fold])
    end

    # A level: averaged, and its min, max and latest kept.
    sig { params(name: String, tags: T::Hash[String, String], at: Float, value: Float, unit: T.nilable(String)).void }
    def gauge(name:, tags:, at:, value:, unit: nil)
      fold = fold_for(name, "gauge", unit, tags, at)
      fold.n += 1
      fold.sum += value
      fold.min = [ fold.min, value ].compact.min
      fold.max = [ fold.max, value ].compact.max
      if at >= fold.last_at
        fold.last = value
        fold.last_at = at
      end
    end

    # An increment.
    sig { params(name: String, tags: T::Hash[String, String], at: Float, value: Float, unit: T.nilable(String)).void }
    def counter(name:, tags:, at:, value:, unit: nil)
      fold = fold_for(name, "counter", unit, tags, at)
      fold.n += 1
      fold.sum += value
    end

    # A distribution already summarized: `n` observations adding up to
    # `sum`, with the sketch of where they fell.
    sig do
      params(name: String, tags: T::Hash[String, String], at: Float, n: Integer, sum: Float,
             min: T.nilable(Float), max: T.nilable(Float), sketch: Telemetry::Sketch, unit: T.nilable(String)).void
    end
    def dist(name:, tags:, at:, n:, sum:, min:, max:, sketch:, unit: nil)
      fold = fold_for(name, "dist", unit, tags, at)
      fold.n += n
      fold.sum += sum
      fold.min = [ fold.min, min ].compact.min
      fold.max = [ fold.max, max ].compact.max
      combined = fold.sketch || Telemetry::Sketch.new
      combined.merge!(sketch)
      fold.sketch = combined
    end

    sig { returns(Integer) }
    def size = @folds.size

    sig { returns(T::Boolean) }
    def empty? = @folds.empty?

    # The folds as glass-ingest/1 `metric` records.
    sig { returns(T::Array[T::Hash[String, T.untyped]]) }
    def records
      @folds.values.map do |fold|
        {
          "t" => "metric", "ts" => fold.start, "name" => fold.name, "kind" => fold.kind, "unit" => fold.unit,
          "tags" => fold.tags, "n" => fold.n, "sum" => fold.sum, "min" => fold.min, "max" => fold.max,
          "last" => fold.last, "sk" => fold.sketch&.to_pairs
        }.compact
      end
    end

    private

    sig do
      params(name: String, kind: String, unit: T.nilable(String), tags: T::Hash[String, String], at: Float).returns(Fold)
    end
    def fold_for(name, kind, unit, tags, at)
      start = (at.floor / SECONDS) * SECONDS
      @folds[[ name, kind, tags.sort, start ]] ||= Fold.new(name: name, kind: kind, unit: unit, tags: tags, start: start)
    end
  end
end
