# typed: strict
# frozen_string_literal: true

module Fog
  # Level 1 of the fog integration: read what fog knows
  # through its MCP tools and keep it. Fog samples container stats every ten
  # seconds and health every thirty and keeps both only in memory; Glass is
  # the history fog deliberately does not keep.
  #
  # One pass: the roster (an app in fog is an app in Glass, marked silent
  # until it reports — unless a person removed it from Glass, which
  # `AppSetting#fog_ignored_apps` remembers), container vitals and whether it is up as
  # `fog.container.*` metrics, health transitions and deploys as markers.
  class Sync
    extend T::Sig

    # Container vitals fog reports per app (apps.AppStatus), as metrics.
    VITALS = T.let({
      "cpuPercent" => [ "fog.container.cpu_pct", "percent" ],
      "memUsage" => [ "fog.container.memory_bytes", "bytes" ],
      "memLimit" => [ "fog.container.memory_limit_bytes", "bytes" ],
      "netInBps" => [ "fog.container.net_in_bps", "bytes" ],
      "netOutBps" => [ "fog.container.net_out_bps", "bytes" ],
      "diskReadBps" => [ "fog.container.disk_read_bps", "bytes" ],
      "diskWriteBps" => [ "fog.container.disk_write_bps", "bytes" ]
    }.freeze, T::Hash[String, [ String, String ]])

    # 1 while the container runs and its health check passes, 0 while it
    # does not: uptime is this gauge's mean, and a monitor can hold it to 1.
    UP = "fog.container.up"

    class Result < T::Struct
      const :apps, Integer
      const :created, Integer
      const :points, Integer
      const :markers, Integer
    end

    sig { params(household: Household, client: McpClient, now: Time).returns(Result) }
    def self.call(household:, client:, now: Time.now.utc)
      new(household: household, client: client, now: now).call
    end

    sig { params(household: Household, client: McpClient, now: Time).void }
    def initialize(household:, client:, now:)
      @household = household
      @client = client
      @now = now
      @created = T.let(0, Integer)
      @markers = T.let(0, Integer)
      @settings = T.let(nil, T.nilable(AppSetting))
    end

    sig { returns(Result) }
    def call
      statuses = Array(@client.call_tool("fog_apps_list")["apps"]).grep(Hash)
      points = T.let([], T::Array[Ingest::Records::Metric::Point])
      apps = T.let({}, T::Hash[String, App])
      statuses.each do |status|
        app = app_for(status)
        next if app.nil?

        apps[status["name"].to_s] = app
        points.concat(vitals_for(status))
        note_health(app, status)
        note_deploys(app, status)
        # Merged, not replaced: Fog::Stdout keeps its cursor here too.
        app.update_columns(fog_state: app.fog_state.merge("rev" => status["currentRev"], "deploy" => status["lastDeployId"], "healthy" => status["healthy"], "state" => status["state"], "hosts" => status["hosts"])) # rubocop:disable Rails/SkipsModelValidations
      end
      write_points(points, apps)
      Result.new(apps: statuses.size, created: @created, points: points.size, markers: @markers)
    end

    private

    # The Glass app for a fog app: matched by fog name, else by slug, else
    # made — silent until it reports, which the Overview says. One a person
    # removed from Glass is not made again: fog still lists it every pass,
    # and a removal has to outlast the minute (Settings › Fog follows it
    # again). Asked at the moment of making, so a removal mid-pass holds.
    sig { params(status: T::Hash[String, T.untyped]).returns(T.nilable(App)) }
    def app_for(status)
      name = status["name"].to_s
      return nil if name.blank? || !App::SLUG_FORMAT.match?(name)

      app = App.adopt_from_fog!(@household, name, create: !settings.fog_ignores?(name))
      @created += 1 if app&.previously_new_record?
      app
    end

    sig { returns(AppSetting) }
    def settings = @settings ||= AppSetting.current

    # A point per vital fog has a fresh reading for. Absent is absent: fog
    # sends nil until its sampler has read the container, and nil stays
    # nil here.
    sig { params(status: T::Hash[String, T.untyped]).returns(T::Array[Ingest::Records::Metric::Point]) }
    def vitals_for(status)
      points = VITALS.filter_map do |field, (metric, unit)|
        value = status[field]
        next unless value.is_a?(Numeric) && value.to_f.finite?

        gauge(status, metric, unit, value.to_f)
      end
      up = up?(status)
      points << gauge(status, UP, nil, up ? 1.0 : 0.0) unless up.nil?
      points
    end

    # Whether fog says the app is up, or nil when that is not a question:
    # an app never deployed, or stopped on purpose, is not an outage and
    # must not count against its uptime.
    sig { params(status: T::Hash[String, T.untyped]).returns(T.nilable(T::Boolean)) }
    def up?(status)
      state = status["state"]
      return nil if !state.is_a?(String) || state.blank? || state == "new"
      return nil if status["desiredState"].is_a?(String) && status["desiredState"] != "running"

      state == "running" && status["healthy"] != false
    end

    sig { params(status: T::Hash[String, T.untyped], metric: String, unit: T.nilable(String), value: Float).returns(Ingest::Records::Metric::Point) }
    def gauge(status, metric, unit, value)
      Ingest::Records::Metric::Point.new(
        ts: Time.at(@now.to_i - (@now.to_i % 10)).utc, name: metric, kind: Telemetry::MetricSeries::Kind::Gauge, unit: unit,
        tags: { "app" => status["name"].to_s, "source" => "fog" }, n: 1, sum: value, min: value, max: value, last: value, sketch: nil
      )
    end

    # Points belong to the app they describe (`apps`, by fog's name, as this
    # pass matched them); the series resolver and the writer are the ingest
    # path's, so a fog vital is a metric like any other.
    sig { params(points: T::Array[Ingest::Records::Metric::Point], apps: T::Hash[String, App]).void }
    def write_points(points, apps)
      points.group_by { |point| point.tags["app"] }.each do |name, group|
        app = apps[name.to_s]
        next if app.nil?

        ids = Ingest::SeriesResolver.resolve(app, group)
        rows = group.zip(ids).map do |point, id|
          { series_id: id, ts: point.ts, n: point.n, sum: point.sum, min: point.min, max: point.max, last: point.last, sketch: nil }
        end
        Telemetry::MetricPoint.insert_all!(rows, returning: false, record_timestamps: false) # rubocop:disable Rails/SkipsModelValidations
      end
    end

    sig { params(app: App, status: T::Hash[String, T.untyped]).void }
    def note_health(app, status)
      healthy = status["healthy"]
      before = app.fog_state["healthy"]
      return if healthy.nil? || before.nil? || healthy == before

      marker(app, healthy ? "Healthy again" : "Health check failing", kind: healthy ? "event" : "incident", attrs: { "fog" => "health" })
    end

    # A deploy fog has since finished: fog_app_get carries the last few
    # deploys with their outcome; each becomes a marker once.
    #
    # fog's rev is the app's configuration, not a deploy: an update or a
    # rollback deploys the rev already current, so watching it alone missed
    # every one. The newest finished deploy's id (`lastDeployId`) moves with
    # each; a fog too old to send it is watched by rev, as before.
    sig { params(app: App, status: T::Hash[String, T.untyped]).void }
    def note_deploys(app, status)
      return unless deployed_since?(app, status)

      detail = @client.call_tool("fog_app_get", { "name" => status["name"].to_s })
      deploys = Array(detail["deploys"])
      deploys.each do |deploy|
        next unless deploy.is_a?(Hash) && deploy["rev"].is_a?(Integer) && deploy["status"].to_s != "running"

        at = deploy_time(deploy)
        next if marker_exists?(app, deploy, at)

        failed = deploy["status"].to_s == "failed"
        title = "Deploy ##{deploy['rev']} #{deploy['status']}#{deploy['actor'].present? ? " by #{deploy['actor']}" : ''}"
        attrs = { "fog" => "deploy", "deploy" => deploy["id"].is_a?(Integer) ? deploy["id"] : nil,
                  "rev" => deploy["rev"], "status" => deploy["status"] }.compact
        # fog tells how only the newest deploy failed.
        attrs.merge!(failure_attrs(detail)) if failed && deploy.equal?(deploys.first)
        marker(app, title, kind: failed ? "incident" : "deploy", attrs: attrs, at: at)
      end
    end

    # What a failure said, as fog_app_get gives it for the newest deploy:
    # the line it died on (Triage's Deploys reads it, and finds the same
    # line in another app's failed deploy) and fog's diagnosis, when the
    # log matched a shape fog knows.
    sig { params(detail: T::Hash[String, T.untyped]).returns(T::Hash[String, String]) }
    def failure_attrs(detail)
      diagnosis = detail["lastFailureDiagnosis"]
      { "failure" => FailureLine.of(detail["lastFailureLog"].to_s),
        "diagnosis" => diagnosis.is_a?(Hash) ? diagnosis["title"].to_s.presence&.first(200) : nil }.compact
    end

    sig { params(deploy: T::Hash[String, T.untyped]).returns(Time) }
    def deploy_time(deploy)
      Time.iso8601(deploy["finishedAt"].presence || deploy["startedAt"].to_s).utc
    rescue ArgumentError
      @now
    end

    sig { params(app: App, status: T::Hash[String, T.untyped]).returns(T::Boolean) }
    def deployed_since?(app, status)
      last = status["lastDeployId"]
      return last != app.fog_state["deploy"] if last.is_a?(Integer)

      rev = status["currentRev"]
      rev.is_a?(Integer) && rev != app.fog_state["rev"] ? true : false
    end

    # A deploy is marked once: by fog's id for it, or — for a marker made
    # before fog sent one, or by a fog that still does not — by its rev and
    # the moment it ended, which tells apart two deploys of the same rev.
    sig { params(app: App, deploy: T::Hash[String, T.untyped], at: Time).returns(T::Boolean) }
    def marker_exists?(app, deploy, at)
      markers = Telemetry::Marker.where(app_id: app.telemetry_id, source: "fog", ts: (@now - 30.days)..)
      same = markers.where("attrs->>'deploy' IS NULL AND attrs->>'rev' = ? AND ts = ?", deploy["rev"].to_s, at)
      same = markers.where("attrs->>'deploy' = ?", deploy["id"].to_s).or(same) if deploy["id"].is_a?(Integer)
      same.exists?
    end

    sig { params(app: App, title: String, kind: String, attrs: T::Hash[String, T.untyped], at: Time).void }
    def marker(app, title, kind:, attrs:, at: @now)
      Telemetry::Partitions.ensure_for!([ "markers" ], at) if at < @now - 86_400
      Telemetry::Marker.insert!({ ts: at, app_id: app.telemetry_id, kind: kind, title: title, release: nil, source: "fog", attrs: attrs }) # rubocop:disable Rails/SkipsModelValidations
      @markers += 1
    end
  end
end
