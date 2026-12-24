# typed: strict
# frozen_string_literal: true

# Horn, the household's notification router: Glass says an incident opened
# or a monitor recovered, and Horn decides who hears of it, where and how
# loudly. Connecting Horn's `notify` offer on Glass's Integrations tab in fog
# sets HORN_URL and HORN_TOKEN (fog mints the token, so it is not entered in
# Settings); without them there is no client and a push goes to ntfy, as it
# did before (Notifier). The token may send and ask after what it sent, and
# nothing else.
class HornClient
  extend T::Sig
  include UpstreamHttpClient
  include HouseholdUpstream

  PATH = "/api/v1/notifications"

  sig { returns(T.nilable(HornClient)) }
  def self.from_env
    url = ENV["HORN_URL"].presence
    token = ENV["HORN_TOKEN"].presence
    url && token ? new(base_url: url, token: token) : nil
  end

  sig { override.returns(String) }
  def service_name = "Horn"

  # One notification, in Horn's words: title, body, url, category (the id of
  # one of Notifier::SIGNALS), collapse_key, labels, resolved. No `to`: the
  # household chooses in Horn what happens for each signal. The same
  # idempotency key within a day is the same notification, so saying it
  # again never tells anybody twice. Horn answers once it is written down
  # (202, or 200 for one it already had), not once it is delivered.
  sig { params(notification: T::Hash[String, T.untyped], idempotency_key: String).void }
  def notify(notification, idempotency_key:)
    http_post_json("#{base_url}#{PATH}", body: notification, headers: { "Idempotency-Key" => idempotency_key.truncate(200) })
  end
end
