# typed: strict
# frozen_string_literal: true

# A stretch of time a monitor was alerting.
class Incident < ApplicationRecord
  extend T::Sig
  include HouseholdScoped

  # Why it closed.
  class Reason < T::Enum
    include ApplicationEnum
    enums do
      # The condition stopped holding (or its query no longer answers).
      Recovered = new("recovered")
      # Someone turned the monitor off: nothing evaluates it any more.
      MonitorDisabled = new("monitor_disabled")
      # Devop resolved the issue it kept for it. Should the condition still
      # hold, the monitor alerts again and a new incident opens.
      ResolvedInDevop = new("resolved_in_devop")
    end
  end

  belongs_to :monitor, class_name: "MonitorRule", inverse_of: :incidents

  attribute :closed_reason, Reason, allow_nil: true

  scope :open, -> { where(closed_at: nil) }

  sig { returns(T::Boolean) }
  def open? = closed_at.nil?
end
