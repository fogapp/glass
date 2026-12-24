# typed: strict
# frozen_string_literal: true

# Glass reporting itself, switched on in Settings › Apps rather than by
# copying a key into its own environment. fog will not connect an app to
# itself, and the agent gem is inert without a key, so Glass mints an
# ingest key for its own app and keeps it (`AppSetting#self_report_token`,
# encrypted) with the address it reaches itself at. Every process —
# web replicas and the job worker alike — connects its agent to that key
# the next time it does any work (`apply`, from the executor), and lets
# go of it the same way once it is switched off.
#
# A key in Glass's environment (`GLASS_API_KEY`, the way every other app
# reports) wins: then this has nothing to do, and the console says so.
module SelfReport
  extend T::Sig

  # Glass's own app: fog's name for it, and the slug it is known by off fog.
  SLUG = "glass"
  KEY_NAME = "Glass itself"

  class Status < T::Struct
    const :on, T::Boolean
    # Reporting with GLASS_API_KEY from its environment, not a key it keeps.
    const :env, T::Boolean
    const :app, T.nilable(App)
  end

  MUTEX = Mutex.new

  sig { returns(T::Boolean) }
  def self.env? = ENV["GLASS_API_KEY"].present?

  sig { params(household: Household).returns(Status) }
  def self.status(household)
    if env?
      app = IngestKey.authenticate(ENV.fetch("GLASS_API_KEY"))&.app
      return Status.new(on: true, env: true, app: app&.household_id == household.id ? app : nil)
    end

    key = live_key(AppSetting.current)
    Status.new(on: !key.nil?, env: false, app: key&.app || household.apps.find_by(slug: SLUG))
  end

  # Mints the key and keeps it. `url` is where Glass's processes reach it:
  # GLASS_URL when fog set it (http://glass), else the address the console
  # was asked at.
  sig { params(household: Household, url: String).void }
  def self.enable!(household:, url:)
    setting = AppSetting.current
    return if live_key(setting)

    app = T.let(nil, T.nilable(App))
    ActiveRecord::Base.transaction do
      app = app_for(household)
      key = IngestKey.generate(app: app, name: KEY_NAME)
      raise ActiveRecord::RecordInvalid, key.record unless key.record.persisted?

      setting.update!(self_report_key: key.record, self_report_token: key.token,
        self_report_url: ENV["GLASS_URL"].presence || url)
    end
    Activity.record(source: "apps", event: "self_report.enabled", household_id: household.id, subject: app,
      summary: "Glass reports itself, with a key it keeps")
    apply(setting)
  end

  # Revokes the key, so a process that has not let go yet is refused and
  # stops on its own (the agent halts on 401).
  sig { params(household: Household).void }
  def self.disable!(household:)
    setting = AppSetting.current
    key = setting.self_report_key
    return if key.nil? && setting.self_report_token.nil?

    key&.revoke!
    setting.update!(self_report_key: nil, self_report_token: nil, self_report_url: nil)
    Activity.record(source: "apps", event: "self_report.disabled", household_id: household.id,
      summary: "Glass stopped reporting itself: its key is revoked")
    apply(setting)
  end

  # Points this process's agent where the setting says, when it is not
  # there already. Cheap enough for every request and job: the setting is
  # AppSetting's memo, re-read every 30 seconds. Never raises into the work
  # it runs before.
  sig { params(setting: T.nilable(AppSetting)).void }
  def self.apply(setting = nil)
    return if env? || !Rails.configuration.x.self_report

    setting ||= AppSetting.cached
    key = live_key(setting)
    url = key ? setting.self_report_url : nil
    token = key ? setting.self_report_token : nil
    return if connected?(url, token)

    MUTEX.synchronize do
      Glass.connect(url: url, api_key: token) unless connected?(url, token)
    end
  rescue StandardError => e
    Rails.logger.warn("self report: #{e.class}: #{e.message}")
  end

  sig { params(url: T.nilable(String), token: T.nilable(String)).returns(T::Boolean) }
  def self.connected?(url, token)
    config = Glass.config
    config.url == url && config.api_key == token
  end
  private_class_method :connected?

  # The kept key, while it still works: one revoked in Settings › Apps'
  # key list is off here too.
  sig { params(setting: AppSetting).returns(T.nilable(IngestKey)) }
  def self.live_key(setting)
    key = setting.self_report_key
    key if key && !key.revoked? && setting.self_report_token.present? && setting.self_report_url.present?
  end
  private_class_method :live_key

  # The app fog syncs for Glass, or the one named for it, or a new one.
  sig { params(household: Household).returns(App) }
  def self.app_for(household)
    AppSetting.current.follow_fog_apps!([ SLUG ])
    apps = household.apps
    apps.find_by(fog_name: SLUG) || apps.find_by(slug: SLUG) || apps.create!(name: "Glass", slug: SLUG)
  end
  private_class_method :app_for
end
