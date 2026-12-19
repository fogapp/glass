# typed: strict
# frozen_string_literal: true

# fog-pages/1 (fog's docs/pages-contract.md): what a page of Glass's says,
# for another app given a link to it. Fog asks, authenticated by
# FOG_API_TOKEN; what is read, and for whom, is Fog::Pages.
class FogPagesController < ActionController::API
  extend T::Sig
  include FogContractAuth

  sig { void }
  def create
    status, body = Fog::Pages::ROUTER.answer(request.raw_post)
    render json: body, status: status
  end
end
