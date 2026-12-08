# typed: strict
# frozen_string_literal: true

module Ingest
  # InfluxDB line protocol (docs/ingest-standards.md), as Proxmox, Telegraf,
  # Home Assistant and most appliances write it:
  #
  #   measurement[,tag=value…] field=value[,field=value…] [timestamp]
  #
  # Every numeric field of every line becomes a gauge named
  # `measurement.field` (just `measurement` for a field called `value`),
  # tagged with the line's tags. Line protocol does not say whether a number
  # is a level or a running total, so it is kept as the level it was sent
  # as. Booleans are 1 and 0; strings are not metrics and are left out. A
  # line that cannot be read is counted and skipped, never a reason to
  # refuse the rest.
  module Influx
    extend T::Sig

    # Seconds per tick of a timestamp, by the `precision` the sender names:
    # v2 spells them ns/us/ms/s, v1 n/u/ms/s/m/h.
    PRECISION = T.let({
      "ns" => 1e-9, "n" => 1e-9, "us" => 1e-6, "u" => 1e-6, "ms" => 1e-3, "s" => 1.0, "m" => 60.0, "h" => 3600.0
    }.freeze, T::Hash[String, Float])

    FLOAT = /\A[-+]?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?\z/
    INTEGER = /\A[-+]?\d+[iu]\z/
    TRUE_WORDS = T.let(%w[t T true True TRUE].freeze, T::Array[String])
    FALSE_WORDS = T.let(%w[f F false False FALSE].freeze, T::Array[String])

    class Line < T::Struct
      const :measurement, String
      const :tags, T::Hash[String, String]
      # Numeric fields only, booleans as 1.0 and 0.0.
      const :fields, T::Hash[String, Float]
      const :ticks, T.nilable(Integer)
    end

    class Result < T::Struct
      const :window, Window
      # Lines that could not be read, and numeric fields with no usable name.
      const :skipped, Integer
      const :lines, Integer
    end

    class UnknownPrecision < StandardError; end

    sig { params(text: String, precision: T.nilable(String), now: Time).returns(Result) }
    def self.read(text, precision:, now:)
      scale = precision.blank? ? nil : PRECISION[precision.to_s]
      raise UnknownPrecision, "Unknown precision #{precision.inspect}" if precision.present? && scale.nil?

      window = Window.new
      skipped = 0
      lines = 0
      text.each_line(chomp: true) do |raw|
        line = raw.strip
        next if line.empty? || line.start_with?("#")

        lines += 1
        parsed = parse_line(line)
        next skipped += 1 if parsed.nil?

        ticks = parsed.ticks
        at = ticks ? ticks * (scale || inferred_scale(ticks)) : now.to_f
        tags = Coerce.tags(parsed.tags)
        parsed.fields.each do |field, value|
          name = Window.metric_name(field == "value" ? parsed.measurement : "#{parsed.measurement}.#{field}")
          next skipped += 1 if name.nil?

          window.gauge(name: name, tags: tags, at: at, value: value)
        end
      end
      Result.new(window: window, skipped: skipped, lines: lines)
    end

    # With no precision named, InfluxDB reads nanoseconds — and a sender
    # that writes seconds without saying so lands in 1970. A timestamp of
    # this century has a size that says its unit, so it is read by that.
    sig { params(ticks: Integer).returns(Float) }
    def self.inferred_scale(ticks)
      magnitude = ticks.abs
      if magnitude < 1e11 then 1.0
      elsif magnitude < 1e14 then 1e-3
      elsif magnitude < 1e17 then 1e-6
      else 1e-9
      end
    end

    # One line, or nil when it is not line protocol.
    sig { params(line: String).returns(T.nilable(Line)) }
    def self.parse_line(line)
      sections = split(line, " ", quotes: true).reject(&:empty?)
      return nil unless sections.size.between?(2, 3)

      key, field_set, stamp = sections
      series = split(T.must(key), ",", quotes: false)
      measurement = unescape(series.shift.to_s)
      return nil if measurement.empty?

      tags = series.each_with_object({}) do |pair, out|
        name, value = split(pair, "=", quotes: false, limit: 2)
        return nil if name.nil? || value.nil? || name.empty?

        out[unescape(name)] = unescape(value)
      end

      fields = {}
      split(T.must(field_set), ",", quotes: true).each do |pair|
        name, raw = split(pair, "=", quotes: true, limit: 2)
        return nil if name.nil? || raw.nil? || name.empty? || raw.empty?

        value = field_value(raw)
        return nil if value == :invalid

        fields[unescape(name)] = value if value.is_a?(Float)
      end

      ticks = nil
      if stamp
        return nil unless stamp.match?(/\A-?\d+\z/)

        ticks = stamp.to_i
      end
      Line.new(measurement: measurement, tags: tags, fields: fields, ticks: ticks)
    end

    # A field's value: a Float for a number or a boolean, nil for a string
    # (valid, not a metric), :invalid for anything else.
    sig { params(raw: String).returns(T.nilable(T.any(Float, Symbol))) }
    def self.field_value(raw)
      return (raw.size >= 2 && raw.end_with?('"') ? nil : :invalid) if raw.start_with?('"')
      return raw.chop.to_i.to_f if INTEGER.match?(raw) && !(raw.end_with?("u") && raw.start_with?("-"))
      return 1.0 if TRUE_WORDS.include?(raw)
      return 0.0 if FALSE_WORDS.include?(raw)
      return :invalid unless FLOAT.match?(raw)

      number = raw.to_f
      number.finite? ? number : :invalid
    end
    private_class_method :field_value

    # Split on a separator that is not backslash-escaped (nor, with
    # `quotes`, inside a double-quoted string field). The parts keep their
    # escapes; `unescape` removes them once the structure is known.
    sig { params(text: String, separator: String, quotes: T::Boolean, limit: Integer).returns(T::Array[String]) }
    def self.split(text, separator, quotes:, limit: 0)
      parts = T.let([], T::Array[String])
      current = +""
      quoted = T.let(false, T::Boolean)
      escaped = T.let(false, T::Boolean)
      text.each_char do |char|
        if escaped
          current << char
          escaped = false
        elsif char == "\\"
          current << char
          escaped = true
        elsif quotes && char == '"'
          current << char
          quoted = !quoted
        elsif char == separator && !quoted && (limit.zero? || parts.size < limit - 1)
          parts << current
          current = +""
        else
          current << char
        end
      end
      parts << current
    end
    private_class_method :split

    sig { params(text: String).returns(String) }
    def self.unescape(text) = text.gsub(/\\([,= "\\])/, '\1')
    private_class_method :unescape
  end
end
