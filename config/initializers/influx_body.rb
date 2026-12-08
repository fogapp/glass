# typed: true
# frozen_string_literal: true

# An InfluxDB write body is line protocol whatever its Content-Type says,
# and senders say all sorts: `curl --data-binary` labels it a form, which
# would have Rails parse it as form parameters before the controller reads
# it — and a gzipped one refuse as badly encoded. So under /ingest/influx a
# body is plain text, before anything else looks at it.
class InfluxBodyIsText
  PREFIX = "/ingest/influx/"

  def initialize(app)
    @app = app
  end

  def call(env)
    env["CONTENT_TYPE"] = "text/plain" if env["PATH_INFO"].to_s.start_with?(PREFIX)
    @app.call(env)
  end
end

Rails.application.config.middleware.insert_before 0, InfluxBodyIsText
