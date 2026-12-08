# typed: strict
# frozen_string_literal: true

# OTLP/HTTP metrics (docs/ingest-standards.md): what an OpenTelemetry SDK or
# Collector exports when its endpoint is `{GLASS_URL}/ingest/otlp`. Binary
# protobuf (the default) and JSON both, gzipped or not; the ingest key in
# `Authorization: Bearer`, as OTEL_EXPORTER_OTLP_HEADERS puts it.
#
# Answers as the OTLP spec says: 200 with an ExportMetricsServiceResponse —
# carrying `partial_success` when some data points could not be read — and,
# when refused, a google.rpc.Status in the request's own encoding. 429 comes
# with Retry-After, which exporters honour.
class IngestOtlpController < ActionController::API
  extend T::Sig

  include BearerToken
  include IngestGate

  PROTOBUF = "application/x-protobuf"
  JSON_TYPE = "application/json"
  # google.rpc.Code, by the HTTP status it is sent with.
  RPC_CODES = T.let({
    bad_request: 3, unauthorized: 16, too_many_requests: 8, content_too_large: 3, unsupported_media_type: 3
  }.freeze, T::Hash[Symbol, Integer])

  sig { void }
  def metrics
    return render_ingest_error("Send #{PROTOBUF} or #{JSON_TYPE}", :unsupported_media_type) if encoding.nil?

    key = admit(bearer_token)
    return if key.nil?

    now = Time.now.utc
    result = Ingest::Otlp::Metrics.read(decode(Ingest::Body.read(request, binary: encoding == :protobuf)), app_id: T.must(key.app).telemetry_id,
      remote: request.remote_ip.to_s, now: now)
    if result.senders.sum { |sender| sender.window.size } > Ingest::Batch::MAX_RECORDS
      return render_ingest_error("More than #{Ingest::Batch::MAX_RECORDS} series windows in one export", :content_too_large)
    end

    Ingest::Receiver.metrics(key: key, senders: result.senders.map { |sender| [ sender.header, sender.window ] }, now: now)
    reply(result.rejected)
  rescue Ingest::Body::TooLarge => e
    render_ingest_error(e.message, :content_too_large)
  rescue Ingest::Body::Unreadable, Ingest::Otlp::Wire::Malformed => e
    render_ingest_error(e.message, :bad_request)
  rescue JSON::ParserError
    render_ingest_error("Body is not valid JSON", :bad_request)
  end

  sig { override.params(message: String, status: Symbol).void }
  def render_ingest_error(message, status)
    code = RPC_CODES.fetch(status, 3)
    if encoding == :json
      render json: { code: code, message: message }, status: status
    else
      send_data Ingest::Otlp::Wire.encode([ [ 1, code ], [ 2, message ] ]), type: PROTOBUF, status: status
    end
  end

  private

  sig { returns(T.nilable(Symbol)) }
  def encoding
    case request.media_type
    when PROTOBUF then :protobuf
    when JSON_TYPE then :json
    end
  end

  sig { params(body: String).returns(T::Hash[String, T.untyped]) }
  def decode(body)
    return Ingest::Otlp::Wire.decode(body) if encoding == :protobuf

    doc = JSON.parse(body)
    doc.is_a?(Hash) ? doc : {}
  end

  sig { params(rejected: Integer).void }
  def reply(rejected)
    message = "#{rejected} data points had no value or no usable name"
    if encoding == :json
      body = rejected.positive? ? { partialSuccess: { rejectedDataPoints: rejected.to_s, errorMessage: message } } : {}
      render json: body, status: :ok
    else
      partial = rejected.positive? ? [ [ 1, Ingest::Otlp::Wire.encode([ [ 1, rejected ], [ 2, message ] ]) ] ] : []
      send_data Ingest::Otlp::Wire.encode(partial), type: PROTOBUF, status: :ok
    end
  end
end
