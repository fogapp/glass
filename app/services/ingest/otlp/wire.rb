# typed: strict
# frozen_string_literal: true

module Ingest
  module Otlp
    # An OTLP/HTTP protobuf body (ExportMetricsServiceRequest) decoded into
    # the shape the same request takes as OTLP/JSON — camelCase keys,
    # repeated fields as arrays — so one reader (Otlp::Metrics) serves both
    # encodings.
    #
    # Only what Glass reads is in SCHEMA: anything else is skipped by its
    # wire type, as protobuf intends. The schema has no cycles (AnyValue's
    # arrays and maps are among what is skipped), so a hostile body can be
    # deep only as deep as the schema is.
    #
    # Field numbers are opentelemetry-proto's v1 metrics, common and
    # resource protos; they are frozen upstream.
    module Wire
      extend T::Sig

      class Malformed < StandardError; end

      class Field < T::Struct
        const :name, String
        const :type, Symbol
        const :repeated, T::Boolean, default: false
        const :message, T.nilable(Symbol)
      end

      sig { params(name: String, type: Symbol, repeated: T::Boolean, message: T.nilable(Symbol)).returns(Field) }
      def self.f(name, type, repeated: false, message: nil) = Field.new(name: name, type: type, repeated: repeated, message: message)
      private_class_method :f

      ATTRIBUTES = T.let(f("attributes", :message, repeated: true, message: :key_value), Field)
      START = T.let(f("startTimeUnixNano", :fixed64), Field)
      TIME = T.let(f("timeUnixNano", :fixed64), Field)

      SCHEMA = T.let({
        request: { 1 => f("resourceMetrics", :message, repeated: true, message: :resource_metrics) },
        resource_metrics: {
          1 => f("resource", :message, message: :resource),
          2 => f("scopeMetrics", :message, repeated: true, message: :scope_metrics)
        },
        resource: { 1 => ATTRIBUTES },
        scope_metrics: {
          1 => f("scope", :message, message: :scope),
          2 => f("metrics", :message, repeated: true, message: :metric)
        },
        scope: { 1 => f("name", :string), 2 => f("version", :string) },
        metric: {
          1 => f("name", :string), 3 => f("unit", :string),
          5 => f("gauge", :message, message: :gauge), 7 => f("sum", :message, message: :sum),
          9 => f("histogram", :message, message: :histogram),
          10 => f("exponentialHistogram", :message, message: :exponential_histogram),
          11 => f("summary", :message, message: :summary)
        },
        gauge: { 1 => f("dataPoints", :message, repeated: true, message: :number_point) },
        sum: {
          1 => f("dataPoints", :message, repeated: true, message: :number_point),
          2 => f("aggregationTemporality", :varint), 3 => f("isMonotonic", :bool)
        },
        histogram: {
          1 => f("dataPoints", :message, repeated: true, message: :histogram_point),
          2 => f("aggregationTemporality", :varint)
        },
        exponential_histogram: {
          1 => f("dataPoints", :message, repeated: true, message: :exponential_point),
          2 => f("aggregationTemporality", :varint)
        },
        summary: { 1 => f("dataPoints", :message, repeated: true, message: :summary_point) },
        number_point: {
          7 => ATTRIBUTES, 2 => START, 3 => TIME, 4 => f("asDouble", :double), 6 => f("asInt", :sfixed64),
          8 => f("flags", :varint)
        },
        histogram_point: {
          9 => ATTRIBUTES, 2 => START, 3 => TIME, 4 => f("count", :fixed64), 5 => f("sum", :double),
          6 => f("bucketCounts", :fixed64, repeated: true), 7 => f("explicitBounds", :double, repeated: true),
          10 => f("flags", :varint), 11 => f("min", :double), 12 => f("max", :double)
        },
        exponential_point: {
          1 => ATTRIBUTES, 2 => START, 3 => TIME, 4 => f("count", :fixed64), 5 => f("sum", :double),
          6 => f("scale", :sint), 7 => f("zeroCount", :fixed64),
          8 => f("positive", :message, message: :buckets), 9 => f("negative", :message, message: :buckets),
          10 => f("flags", :varint), 12 => f("min", :double), 13 => f("max", :double)
        },
        buckets: { 1 => f("offset", :sint), 2 => f("bucketCounts", :varint, repeated: true) },
        summary_point: {
          7 => ATTRIBUTES, 2 => START, 3 => TIME, 4 => f("count", :fixed64), 5 => f("sum", :double),
          6 => f("quantileValues", :message, repeated: true, message: :quantile), 8 => f("flags", :varint)
        },
        quantile: { 1 => f("quantile", :double), 2 => f("value", :double) },
        key_value: { 1 => f("key", :string), 2 => f("value", :message, message: :any_value) },
        any_value: {
          1 => f("stringValue", :string), 2 => f("boolValue", :bool), 3 => f("intValue", :int64),
          4 => f("doubleValue", :double)
        }
      }.freeze, T::Hash[Symbol, T::Hash[Integer, Field]])

      VARINT = 0
      I64 = 1
      LEN = 2
      I32 = 5
      TWO_64 = Telemetry::TWO_64
      TWO_63 = Coerce::TWO_63

      sig { params(bytes: String).returns(T::Hash[String, T.untyped]) }
      def self.decode(bytes) = message(bytes.b, :request)

      # A message of varint and length-delimited fields, for the replies
      # (ExportMetricsServiceResponse, google.rpc.Status).
      sig { params(fields: T::Array[[ Integer, T.any(Integer, String) ]]).returns(String) }
      def self.encode(fields)
        fields.each_with_object(+"".b) do |(number, value), out|
          if value.is_a?(Integer)
            out << encode_varint((number << 3) | VARINT) << encode_varint(value)
          else
            out << encode_varint((number << 3) | LEN) << encode_varint(value.bytesize) << value.b
          end
        end
      end

      sig { params(value: Integer).returns(String) }
      def self.encode_varint(value)
        out = +"".b
        loop do
          byte = value & 0x7f
          value >>= 7
          return out << byte.chr if value.zero?

          out << (byte | 0x80).chr
        end
      end

      sig { params(bytes: String, type: Symbol).returns(T::Hash[String, T.untyped]) }
      def self.message(bytes, type)
        fields = SCHEMA.fetch(type)
        out = {}
        reader = Reader.new(bytes)
        until reader.done?
          tag = reader.varint
          number = tag >> 3
          wire = tag & 7
          field = fields[number]
          if field.nil?
            reader.skip(wire)
            next
          end

          values = read_field(reader, field, wire)
          if values.nil?
            # Encoded in a wire type this field never has: not ours to read.
          elsif field.repeated
            (out[field.name] ||= []).concat(values)
          else
            out[field.name] = values.last
          end
        end
        out
      end

      # The value (or, for a packed repeated scalar, values) of one field,
      # or nil when its wire type is not one this field can have — skipped.
      sig { params(reader: Reader, field: Field, wire: Integer).returns(T.nilable(T::Array[T.untyped])) }
      def self.read_field(reader, field, wire)
        expected = wire_type(field.type)
        if wire == expected
          [ scalar(reader, field) ]
        elsif wire == LEN && field.repeated && expected != LEN
          packed = Reader.new(reader.bytes)
          values = []
          values << scalar(packed, field) until packed.done?
          values
        else
          reader.skip(wire)
          nil
        end
      end

      sig { params(reader: Reader, field: Field).returns(T.untyped) }
      def self.scalar(reader, field)
        case field.type
        when :message then message(reader.bytes, T.must(field.message))
        when :string then reader.bytes.force_encoding(Encoding::UTF_8).scrub("�")
        when :varint then reader.varint
        when :bool then reader.varint != 0
        when :int64
          value = reader.varint
          value >= TWO_63 ? value - TWO_64 : value
        when :sint
          value = reader.varint
          (value >> 1) ^ -(value & 1)
        when :fixed64 then reader.fixed("Q<", 8)
        when :sfixed64 then reader.fixed("q<", 8)
        when :double then reader.fixed("E", 8)
        else raise Malformed, "No reader for #{field.type}"
        end
      end

      sig { params(type: Symbol).returns(Integer) }
      def self.wire_type(type)
        case type
        when :message, :string then LEN
        when :fixed64, :sfixed64, :double then I64
        else VARINT
        end
      end

      # A cursor over protobuf bytes. Every read checks the bounds: a
      # truncated or lying body is Malformed, never an index past the end.
      class Reader
        extend T::Sig

        sig { params(bytes: String).void }
        def initialize(bytes)
          @bytes = bytes
          @at = T.let(0, Integer)
        end

        sig { returns(T::Boolean) }
        def done? = @at >= @bytes.bytesize

        sig { returns(Integer) }
        def varint
          value = 0
          shift = 0
          loop do
            raise Malformed, "Varint runs past the end" if done?
            raise Malformed, "Varint is too long" if shift > 63

            byte = T.must(@bytes.getbyte(@at))
            @at += 1
            value |= (byte & 0x7f) << shift
            return value & (TWO_64 - 1) if byte < 0x80

            shift += 7
          end
        end

        sig { params(format: String, size: Integer).returns(T.untyped) }
        def fixed(format, size) = take(size).unpack1(format)

        # A length-delimited field's bytes.
        sig { returns(String) }
        def bytes = take(varint)

        sig { params(wire: Integer).void }
        def skip(wire)
          case wire
          when VARINT then varint
          when I64 then take(8)
          when LEN then bytes
          when I32 then take(4)
          else raise Malformed, "Unsupported wire type #{wire}"
          end
        end

        private

        sig { params(size: Integer).returns(String) }
        def take(size)
          raise Malformed, "Field runs past the end" if size > @bytes.bytesize - @at

          chunk = T.must(@bytes.byteslice(@at, size))
          @at += size
          chunk
        end
      end
    end
  end
end
