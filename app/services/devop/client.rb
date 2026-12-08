# typed: strict
# frozen_string_literal: true

module Devop
  # Devop's door for what another app hands it (devop's docs/submissions.md):
  # a problem under Glass's own key, read back, and withdrawn when it is no
  # longer so. The address and the token are what connecting Devop on Glass's
  # Integrations tab in fog puts in the environment (`DEVOP_URL`,
  # `DEVOP_TOKEN` — a token that can submit and nothing else); without them
  # there is no client and nothing to configure. Devop is on the fog network,
  # a private address by design (HouseholdUpstream).
  class Client
    extend T::Sig
    include UpstreamHttpClient
    include HouseholdUpstream

    # What Devop answers every call with: the submission as it stands.
    Status = T.type_alias { T::Hash[String, T.untyped] }

    sig { returns(T.nilable(Client)) }
    def self.from_env
      url = ENV["DEVOP_URL"].presence
      token = ENV["DEVOP_TOKEN"].presence
      url && token ? new(base_url: url, token: token) : nil
    end

    sig { override.returns(String) }
    def service_name = "Devop"

    # An investigation is queued as the submission lands, so Devop's answer
    # can take longer than a push's would.
    sig { returns(Integer) }
    def read_timeout = 10

    # nil for a key Devop was never handed.
    sig { params(key: String).returns(T.nilable(Status)) }
    def status(key)
      object(http_json(:get, url_for(key)))
    rescue UpstreamHttpClient::Error => e
      raise unless e.status == 404

      nil
    end

    sig { params(key: String, body: T::Hash[Symbol, T.untyped]).returns(Status) }
    def submit(key, body) = object(http_json(:put, url_for(key), body: body))

    # Withdrawing what was never handed over is already done.
    sig { params(key: String).returns(T.nilable(Status)) }
    def withdraw(key)
      object(http_json(:delete, url_for(key)))
    rescue UpstreamHttpClient::Error => e
      raise unless e.status == 404

      nil
    end

    # What Devop already resolved or fixed among its issues bearing these
    # signatures (Triage::Signature#key): devop's docs/submissions.md ›
    # Remedies. At most REMEDY_KEYS a call.
    REMEDY_KEYS = 50
    # Asked while Triage's list is read: a slow answer is not worth holding
    # the list for.
    REMEDIES_TIMEOUT = 3

    sig { params(keys: T::Array[String]).returns(T::Array[Status]) }
    def remedies(keys)
      return [] if keys.empty?

      url = "#{base_url}/api/v1/remedies?#{{ signatures: keys.first(REMEDY_KEYS).join(',') }.to_query}"
      body = object(http_json(:get, url, read_timeout: REMEDIES_TIMEOUT))
      Array(body["remedies"]).grep(Hash)
    end

    private

    sig { params(key: String).returns(String) }
    def url_for(key) = "#{base_url}/api/v1/submissions/#{ERB::Util.url_encode(key)}"

    sig { params(response: UpstreamHttpClient::Response).returns(Status) }
    def object(response) = response.json_object!(error_class, service_name)
  end
end
