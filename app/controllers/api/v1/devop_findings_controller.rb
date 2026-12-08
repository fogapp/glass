# typed: strict
# frozen_string_literal: true

module Api
  module V1
    # A Triage finding and Devop (Devop::Handover, Devop::TriageReport):
    # the issue Devop already keeps for it when it found it itself, or —
    # when it doesn't — handing it over, and taking it back. Glass keeps
    # nothing about it; the key is the finding id's.
    class DevopFindingsController < BaseController
      include DevopAnswers

      # GET /api/v1/triage/:id/devop
      sig { void }
      def show
        render json: DevopSerializer.answer_json(Devop::Handover.finding_status(subject))
      end

      # PUT /api/v1/triage/:id/devop { from, to } — the range the person is
      # looking at: the finding is worked up over it, as they see it.
      sig { void }
      def update
        from, to = range_param(default: nil)
        window = Triage::Window.around(from: from, to: to)
        render json: DevopSerializer.answer_json(Devop::Handover.submit_finding(current_household!, window: window, subject: subject, by: current_user!))
      end

      # DELETE /api/v1/triage/:id/devop — Devop goes back to watching it itself.
      sig { void }
      def destroy
        render json: DevopSerializer.answer_json(Devop::Handover.withdraw_finding(subject, by: current_user!))
      end

      private

      sig { returns(Triage::Subject) }
      def subject
        Triage::Subject.parse(params[:id].to_s) || raise(Devop::Handover::NotFound, "No such finding")
      end
    end
  end
end
