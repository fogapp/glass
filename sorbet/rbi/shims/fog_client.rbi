# typed: true

# The part of fog-client's core (lib/fog_client.rb) Glass reads: the fog API
# surface fog injects (FOG_API_URL, FOG_API_TOKEN). The sign-in kit's shim is
# fog_client_signin.rbi, copied from the gem.
module FogClient
  sig { returns(T.nilable(String)) }
  def self.url; end

  sig { returns(T.nilable(String)) }
  def self.token; end

  sig { returns(T::Boolean) }
  def self.available?; end

  # Array of Integration structs, or nil when fog could not be asked —
  # AppConnectionSerializer reads them.
  sig do
    params(person: T.nilable(String), open_timeout: T.nilable(Integer), read_timeout: T.nilable(Integer)).returns(T.untyped)
  end
  def self.integrations(person: nil, open_timeout: nil, read_timeout: nil); end
end
