# typed: strict
# frozen_string_literal: true

module Api
  module V1
    # An error-level log line handed to Devop (Devop::Handover): whether
    # Devop has it and what it made of it, handing it over, and taking it
    # back. The line is named by its app, its timestamp and (for lines that
    # share an instant) the mark of its message, and found again
    # through the read path; Glass keeps nothing about the hand-over itself.
    class DevopSubmissionsController < BaseController
      include DevopAnswers

      # GET /api/v1/devop/submission?app&ts&mark
      sig { void }
      def show
        render json: DevopSerializer.answer_json(Devop::Handover.status(context, **line))
      end

      # PUT /api/v1/devop/submission { app, ts, mark }
      sig { void }
      def update
        render json: DevopSerializer.answer_json(Devop::Handover.submit(context, **line, by: current_user!))
      end

      # DELETE /api/v1/devop/submission?app&ts&mark — it is no longer so.
      sig { void }
      def destroy
        render json: DevopSerializer.answer_json(Devop::Handover.withdraw(context, **line, by: current_user!))
      end

      private

      sig { returns(Query::Context) }
      def context = Query::Context.new(current_household!)

      sig { returns({ app: String, ts: Float, mark: T.nilable(String) }) }
      def line
        ts = T.let(Float(params.require(:ts).to_s, exception: false), T.nilable(Float))
        raise Query::Invalid, "“ts” is the line's time, in Unix seconds" if ts.nil? || !ts.finite? || ts <= 0

        { app: params.require(:app).to_s.downcase, ts: ts, mark: params[:mark].to_s[/\A\h{8}\z/] }
      end
    end
  end
end
