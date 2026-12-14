# typed: strict
# frozen_string_literal: true

module Api
  module V1
    # The other apps on this fog on either end of a connection with Glass:
    # the apps that could report to it and don't yet, and the apps Glass
    # itself can use (fog:docs/integrations-contract.md, "From an app's own
    # pages"). Fog names them and says where its operator connects each;
    # connecting stays fog's to do. Anyone signed in may ask: fog hands the
    # link only to its own operator, whatever they are in Glass. Outside
    # fog, or on a fog too old to say, the list is empty.
    class AppConnectionsController < BaseController
      sig { void }
      def index
        render json: AppConnectionSerializer.list_json(FogClient.integrations(person: fog_address) || [])
      end

      private

      # Who is asking, as fog knows them. Someone who signed in some other
      # way is nobody to fog, and is offered no link.
      sig { returns(String) }
      def fog_address
        issuer = FogClient::Signin.config&.issuer
        return "" if issuer.nil?

        current_user!.identities.find_by(issuer: issuer)&.subject.to_s
      end
    end
  end
end
