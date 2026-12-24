# typed: false
# frozen_string_literal: true

# Glass reporting itself with the key it keeps (SelfReport): each process
# connects its agent before the next piece of work it does, a request or a
# job, so switching it on in one process reaches the others within
# AppSetting's 30-second memo, with no restart. Off in tests, which drive
# SelfReport.apply themselves.
Rails.application.config.x.self_report = !Rails.env.test?

Rails.application.config.after_initialize do |app|
  app.executor.to_run { SelfReport.apply }
end
