# typed: strict
# frozen_string_literal: true

module Api
  module V1
    # A machine connecting itself to Glass (DeviceAuthorization). Starting
    # and collecting are the machine's, with no credential yet; looking at a
    # code and deciding it are a signed-in admin's, on the console's
    # /connect page.
    class DeviceAuthorizationsController < BaseController
      skip_before_action :require_auth, only: %i[create token]
      skip_before_action :deny_guest_writes, only: %i[create token]
      before_action :require_admin!, only: %i[show approve deny]

      rate_limit to: 10, within: 1.minute, only: :create
      rate_limit to: 30, within: 1.minute, only: :token

      sig { void }
      def create
        household = Household.instance
        return render_errors("Glass isn't set up yet.", status: :service_unavailable) if household.nil?

        record, device_code = DeviceAuthorization.start!(household: household,
          client: params[:client].to_s.strip.presence || "agent",
          device: params[:device].to_s.strip.presence || "a machine",
          app_slug: params[:app].to_s.strip.presence || params[:client].to_s.strip.presence || "agent")
        page = "#{request.base_url}/connect"
        render json: {
          device_code: device_code, user_code: record.user_code,
          verification_uri: page, verification_uri_complete: "#{page}?code=#{record.user_code}",
          expires_in: DeviceAuthorization::LIFETIME.to_i, interval: DeviceAuthorization::INTERVAL
        }, status: :created
      rescue ActiveRecord::RecordInvalid => e
        render_errors(e.record)
      end

      # The machine asking whether it's been approved. The status says
      # what to do: 202 ask again in `interval` seconds, 200 here's the key,
      # 403 turned down, 410 too late or already collected, 404 not a code
      # Glass issued.
      sig { void }
      def token
        record = DeviceAuthorization.for_device(params[:device_code].to_s)
        return render_errors("Glass issued no such code: start again on the machine.", status: :not_found) if record.nil?
        return render_errors("Someone turned this machine down in Glass.", status: :forbidden) if record.status == "denied"
        return render(json: { status: "pending" }, status: :accepted) if record.pending?

        key = record.redeem!
        return render_errors("This code has expired or was already used: start again on the machine.", status: :gone) if key.nil?

        Activity.record(source: "apps", event: "ingest_key.created",
          summary: "#{record.client} on #{record.device} connected to #{record.app_slug}", subject: record.ingest_key)
        render json: { ingest_key: key, app: record.app_slug, url: request.base_url }
      end

      sig { void }
      def show
        record = find_code
        return if record.nil?

        render json: describe(record)
      end

      sig { void }
      def approve
        decide { |record| record.approve!(current_user!) }
      end

      sig { void }
      def deny
        decide { |record| record.deny!(current_user!) }
      end

      private

      sig { returns(T.nilable(DeviceAuthorization)) }
      def find_code
        record = DeviceAuthorization.for_person(current_household!, params[:user_code].to_s)
        render_errors("No machine is waiting with that code. Check it, or start again on the machine.", status: :not_found) if record.nil?
        record
      end

      sig { params(blk: T.proc.params(record: DeviceAuthorization).void).void }
      def decide(&blk)
        record = find_code
        return if record.nil?
        return render_errors("This code is no longer waiting: start again on the machine.", status: :gone) unless record.pending?

        blk.call(record)
        render json: describe(record)
      end

      sig { params(record: DeviceAuthorization).returns(T::Hash[Symbol, T.untyped]) }
      def describe(record)
        app = record.app
        { user_code: record.user_code, client: record.client, device: record.device, app: record.app_slug,
          app_name: app&.name, app_exists: !app.nil?, status: record.expired? && record.status == "pending" ? "expired" : record.status,
          expires_at: record.expires_at }
      end
    end
  end
end
