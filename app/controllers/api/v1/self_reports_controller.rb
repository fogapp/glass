# typed: strict
# frozen_string_literal: true

module Api
  module V1
    # Settings › Apps' "Reporting Glass": whether Glass reports itself, and
    # switching it. Anyone signed in may read it; switching is the admin's.
    class SelfReportsController < BaseController
      before_action :require_admin!, only: :update

      sig { void }
      def show
        render json: SelfReportSerializer.status_json(SelfReport.status(current_household!))
      end

      sig { void }
      def update
        if SelfReport.env?
          return render_errors([ "Glass reports with GLASS_API_KEY from its environment; remove it there to manage this here" ],
            status: :unprocessable_content)
        end

        if bool_param(:on)
          SelfReport.enable!(household: current_household!, url: request.base_url)
        else
          SelfReport.disable!(household: current_household!)
        end
        render json: SelfReportSerializer.status_json(SelfReport.status(current_household!))
      end
    end
  end
end
