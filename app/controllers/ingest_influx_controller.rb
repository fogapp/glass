# typed: strict
# frozen_string_literal: true

require "base64"

# InfluxDB line protocol over HTTP (docs/ingest-standards.md): how Proxmox,
# Telegraf and most appliances that "export to InfluxDB" report to Glass.
# Both write APIs are here — v2 (`/api/v2/write`, `Authorization: Token`) and
# v1 (`/write`, basic auth) — under /ingest/influx, which is what a sender's
# server URL or path prefix is set to. The org, bucket and database a sender
# names are ignored: the ingest key alone says which app the metrics are.
#
# Like IngestController, outside ApplicationController: an ingest key and
# nothing else, never in the URL (it would land in every access log on the
# way). Answers as InfluxDB does — 204 when written, `{code, message}` when
# not — because that is what its senders read.
class IngestInfluxController < ActionController::API
  extend T::Sig

  include IngestGate

  sig { void }
  def write_v2 = write

  sig { void }
  def write_v1 = write

  # What a sender checks before it writes.
  sig { void }
  def ping
    response.set_header("X-Influxdb-Version", "glass")
    head :no_content
  end

  sig { override.params(message: String, status: Symbol).void }
  def render_ingest_error(message, status)
    code = { unauthorized: "unauthorized", too_many_requests: "too many requests", content_too_large: "request too large" }
    render json: { code: code.fetch(status, "invalid"), message: message }, status: status
  end

  private

  sig { void }
  def write
    key = admit(influx_token)
    return if key.nil?

    now = Time.now.utc
    result = Ingest::Influx.read(Ingest::Body.read(request), precision: request.query_parameters["precision"]&.to_s, now: now)
    if result.window.size > Ingest::Batch::MAX_RECORDS
      return render_ingest_error("More than #{Ingest::Batch::MAX_RECORDS} series windows in one write; send fewer lines at a time",
        :content_too_large)
    end
    if result.window.empty? && result.skipped.positive?
      return render_ingest_error("No line could be read as line protocol (#{result.skipped} skipped)", :bad_request)
    end

    Ingest::Receiver.metrics(key: key, senders: [ [ header, result.window ] ], now: now)
    head :no_content
  rescue Ingest::Influx::UnknownPrecision => e
    render_ingest_error(e.message, :bad_request)
  rescue Ingest::Body::TooLarge => e
    render_ingest_error(e.message, :content_too_large)
  rescue Ingest::Body::Unreadable => e
    render_ingest_error(e.message, :bad_request)
  end

  # `Token <key>` (v2), `Bearer <key>`, or basic auth with the key as the
  # password (v1; as the username when the password is empty).
  sig { returns(T.nilable(String)) }
  def influx_token
    scheme, credential = request.headers["Authorization"].to_s.split(" ", 2)
    case scheme
    when "Token", "Bearer" then credential.presence
    when "Basic"
      user, password = Base64.decode64(credential.to_s).split(":", 2)
      password.presence || user.presence
    end
  end

  # The sender, as a process on the Fleet page: where it writes from.
  sig { returns(Ingest::Batch::Header) }
  def header
    Ingest::Batch::Header.new(
      kind: "influx", host: request.remote_ip.to_s, pid: 0, release: nil, started_at: nil,
      runtime: { "client" => "influx", "agent" => request.user_agent.to_s[0, 80].presence }.compact, dropped: {}
    )
  end
end
