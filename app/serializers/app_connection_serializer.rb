# typed: strict
# frozen_string_literal: true

# The other fog apps on either end of a connection with Glass, as its pages
# offer them (FogClient.integrations; fog:docs/integrations-contract.md,
# "From an app's own pages"). `role` is the other app's part: "consumer"
# when it can report to Glass, "provider" when Glass wants it. `connect_url`
# is the page in fog that connects the two, there only when the person
# asking is fog's operator and could use it.
module AppConnectionSerializer
  extend T::Sig

  # integrations are FogClient::Integration structs, untyped at the gem's
  # boundary.
  sig { params(integrations: T::Array[T.untyped]).returns(T::Array[T::Hash[Symbol, T.untyped]]) }
  def self.list_json(integrations)
    integrations.map do |i|
      { app: i.app.to_s, title: i.title.presence, role: i.role.to_s, installed: i.installed == true, state: i.state.to_s,
        incomplete: i.incomplete == true, consent: i.consent == true, restarts: i.restarts == true,
        problem: i.problem.presence, connect_url: i.connect_url.presence }
    end
  end
end
