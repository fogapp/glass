# typed: strict
# frozen_string_literal: true

module Triage
  # What a finding is about with its app taken out: the same problem in two
  # apps has the same signature. A log line's message without its ids and
  # numbers, the error a unit of work fails with, the model a call fails
  # against, the line a failed deploy died on. A detector says what its
  # findings' signatures are (Detector#signature); one whose subject is an
  # app's own code — an endpoint that got slower, a query repeated per row —
  # has none, because two apps' endpoints are never the same thing.
  #
  # The text is for people ("log: Upstream answered #"); the key
  # (`sig:` and 32 hex of its SHA-256) is what Devop stores and matches, so
  # both sides name the problem the same way without either reading the
  # other's words.
  class Signature < T::Struct
    extend T::Sig

    # What kind of thing is being compared: a log line is never matched
    # with a model's name.
    class Family < T::Enum
      include ApplicationEnum
      enums do
        Log = new("log")
        Error = new("error")
        Model = new("model")
        Deploy = new("deploy")
      end
    end

    const :family, Family
    # The shape, as `shape` leaves it.
    const :text, String

    # The longest shape kept: enough to tell two messages apart, short
    # enough for a subject's id.
    MAX_TEXT = 160

    # What varies between two sayings of the same thing, most specific
    # first: each becomes a placeholder so the sayings meet.
    SHAPES = T.let([
      [ /\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/i, "<id>" ],
      [ %r{\b[a-z][a-z0-9+.-]*://[^\s"'<>]+}i, "<url>" ],
      [ /\b[\w.+-]+@[\w-]+(\.[\w-]+)+\b/, "<email>" ],
      [ /\b\d{1,3}(\.\d{1,3}){3}(:\d+)?\b/, "<ip>" ],
      [ /\b(0x)?[0-9a-f]{12,}\b/i, "<hex>" ],
      # Quoted values — but not the apostrophe in "couldn't".
      [ /"[^"]*"|(?<!\w)'[^']*'|`[^`]*`|“[^”]*”/, "<…>" ],
      [ %r{(?<![\w<])/(?:[\w.@%~-]+/)*[\w.@%~-]+}, "<path>" ]
    ].freeze, T::Array[[ Regexp, String ]])

    # A number standing on its own, units kept ("30.5s" → "#s"); not the
    # digits inside a name ("Qwen3", "utf8").
    NUMBER = /(?<![\w.])\d+([.:,]\d+)*/

    # A status said as one ("http 502", "status=503", "status code 404") is
    # what failed, not what varies: a 502 and a 503 are two problems.
    STATUS_BEFORE = /\b(?:https?|status(?:[\s_-]*code)?|code)[\s=:]*\z/i
    STATUS = /\A[1-5]\d\d\z/

    # A message as a shape: the words kept, what varies replaced, space
    # squeezed. Two sayings of one message are one shape.
    sig { params(text: String).returns(String) }
    def self.shape(text)
      shaped = SHAPES.reduce(text.to_s.squish) { |memo, (pattern, placeholder)| memo.gsub(pattern, placeholder) }
      shaped = shaped.gsub(NUMBER) do
        match = T.must(Regexp.last_match)
        number = match[0].to_s
        number.match?(STATUS) && match.pre_match.match?(STATUS_BEFORE) ? number : "#"
      end
      shaped.squeeze(" ").strip.first(MAX_TEXT)
    end

    # A model's name is an identifier, said the same way every time: it is
    # kept as it is.
    sig { params(family: Family, text: String).returns(T.nilable(Signature)) }
    def self.of(family, text)
      shaped = family == Family::Model ? text.to_s.squish.first(MAX_TEXT) : shape(text)
      shaped.match?(/[[:alpha:]]{3}/) ? new(family: family, text: shaped) : nil
    end

    # "log: Upstream answered #" — the subject's name for a shared finding,
    # and what parse reads back.
    sig { returns(String) }
    def to_s = "#{family.serialize}: #{text}"

    sig { params(label: String).returns(T.nilable(Signature)) }
    def self.parse(label)
      family, text = label.split(": ", 2)
      parsed = Family.try_deserialize(family.to_s)
      parsed && text.present? ? new(family: parsed, text: text) : nil
    end

    # What Devop stores and matches; pinned by spec on both sides.
    sig { returns(String) }
    def key = self.class.key_of(to_s)

    sig { params(label: String).returns(String) }
    def self.key_of(label) = "sig:#{Digest::SHA256.hexdigest(label).first(32)}"

    sig { params(other: T.untyped).returns(T::Boolean) }
    def ==(other) = other.is_a?(Signature) && other.to_s == to_s ? true : false

    alias eql? ==

    sig { returns(Integer) }
    def hash = to_s.hash
  end
end
