# typed: strict
# frozen_string_literal: true

module SelfReportSerializer
  extend T::Sig

  sig { params(status: SelfReport::Status).returns(T::Hash[Symbol, T.untyped]) }
  def self.status_json(status)
    app = status.app
    {
      on: status.on, env: status.env,
      app: app ? AppSerializer.app_json(app, health: AppHealth.for([ app ])[app.telemetry_id]) : nil
    }
  end
end
