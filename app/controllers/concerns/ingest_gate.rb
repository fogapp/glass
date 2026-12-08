# typed: strict
# frozen_string_literal: true

# What every ingest endpoint does before it reads a body: the ingest key
# (write-only, one app — never a console credential), then the key's rate
# limit. Renders the refusal itself and answers nil; otherwise the key.
module IngestGate
  extend ActiveSupport::Concern
  extend T::Sig
  extend T::Helpers

  requires_ancestor { ActionController::API }
  abstract!

  # Each endpoint answers errors in the shape its senders read.
  sig { abstract.params(message: String, status: Symbol).void }
  def render_ingest_error(message, status); end

  private

  sig { params(token: T.nilable(String)).returns(T.nilable(IngestKey)) }
  def admit(token)
    key = token.present? ? IngestKey.authenticate(token) : nil
    if key.nil?
      render_ingest_error("Unknown or revoked ingest key", :unauthorized)
      return nil
    end

    verdict = Ingest::RateLimiter.check(key.id)
    unless verdict.allowed
      response.set_header("Retry-After", verdict.retry_after.to_s)
      render_ingest_error("Rate limit exceeded", :too_many_requests)
      return nil
    end
    key
  end
end
