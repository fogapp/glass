# typed: true

# The agent gem (clients/ruby) is outside Sorbet's run; this is the little
# of it the app calls (SelfReport).
module Glass
  class Config
    sig { returns(T.nilable(String)) }
    def url; end

    sig { returns(T.nilable(String)) }
    def api_key; end
  end

  sig { returns(Glass::Config) }
  def self.config; end

  sig { params(url: T.nilable(String), api_key: T.nilable(String)).void }
  def self.connect(url:, api_key:); end
end
