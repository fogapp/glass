# typed: strict
# frozen_string_literal: true

module Devop
  # What Devop already fixed elsewhere, for Triage's shared findings: its
  # resolved issues, and merged fixes, bearing a signature Triage sees now
  # (Client#remedies). Devop keeps the memory of a fix for as long as it
  # keeps the issue, which outlives any range Triage reads — so a problem
  # fixed in one app in the spring is recognised in another in the autumn.
  #
  # Asked while Triage's list is being read, so it is cached for a while and
  # never fails the list: without Devop, or with Devop down, there are none.
  module Remedies
    extend T::Sig

    Remedy = T.type_alias { T::Hash[String, T.untyped] }

    CACHE_TTL = T.let(10.minutes, ActiveSupport::Duration)

    # Remedies by signature key.
    sig { params(keys: T::Array[String]).returns(T::Hash[String, T::Array[Remedy]]) }
    def self.for(keys)
      client = Client.from_env
      wanted = keys.uniq.sort.first(Client::REMEDY_KEYS)
      return {} if client.nil? || wanted.empty?

      cache_key = "devop/remedies/#{Digest::SHA256.hexdigest(wanted.join(','))}"
      rows = Rails.cache.fetch(cache_key, expires_in: CACHE_TTL) { client.remedies(wanted) }
      Array(rows).grep(Hash).group_by { |row| row["signature"].to_s }
    rescue UpstreamHttpClient::Error => e
      Rails.logger.info("Devop remedies unavailable: #{e.message}")
      {}
    end
  end
end
