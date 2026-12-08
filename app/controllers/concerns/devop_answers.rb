# typed: strict
# frozen_string_literal: true

# How a hand-over to Devop (Devop::Handover) fails, said the same way for
# whatever was handed over: a log line (DevopSubmissionsController) or a
# Triage finding (DevopFindingsController).
module DevopAnswers
  extend ActiveSupport::Concern
  extend T::Sig
  extend T::Helpers

  requires_ancestor { Api::V1::BaseController }

  included do
    T.bind(self, T.class_of(Api::V1::BaseController))
    rescue_from Devop::Handover::NotFound, with: :render_gone
    rescue_from Devop::Handover::Refused, with: :render_refused
    rescue_from UpstreamHttpClient::Error, with: :render_upstream
  end

  private

  sig { params(exception: Devop::Handover::NotFound).void }
  def render_gone(exception) = render_errors(exception.message, status: :not_found)

  sig { params(exception: Devop::Handover::Refused).void }
  def render_refused(exception) = render_errors(exception.message)

  # Devop is down, or refused the token: the panel says so.
  sig { params(exception: UpstreamHttpClient::Error).void }
  def render_upstream(exception) = render_errors(exception.message, status: :bad_gateway)
end
