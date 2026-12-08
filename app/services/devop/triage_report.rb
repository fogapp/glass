# typed: strict
# frozen_string_literal: true

module Devop
  # One of Triage's findings as the submission Devop takes (devop's
  # docs/submissions.md › Glass's Triage): the finding worked up, as the
  # same brief an agent gets (Triage::Brief), with its facts.
  #
  # Devop reads Triage itself and keeps an issue per finding, so the key is
  # one both sides work out from the finding's id — `triage:` and a digest
  # of it, the id being the finding's whole subject and longer than a key
  # may be. Devop answers a key it already watches with that issue, and
  # nothing is handed over twice.
  class TriageReport
    extend T::Sig

    DETAILS_LIMIT = LogReport::DETAILS_LIMIT
    FACTS_LIMIT = 20

    sig { params(id: String).returns(String) }
    def self.key(id) = "triage:#{Digest::SHA256.hexdigest(id).first(32)}"

    sig { params(detail: Triage::Detail, window: Triage::Window).void }
    def initialize(detail, window)
      @detail = detail
      @window = window
      @finding = T.let(detail.finding, Triage::Finding)
    end

    sig { returns(String) }
    def key = self.class.key(id)

    sig { returns(String) }
    def title = @finding.title

    # The body of `PUT /api/v1/submissions/:key`.
    sig { returns(T::Hash[Symbol, T.untyped]) }
    def body
      {
        title: @finding.title,
        summary: "#{@finding.summary} Handed over from Glass's Triage.",
        details: Triage::Brief.render(@detail, window: @window).first(DETAILS_LIMIT),
        severity: @finding.severity.serialize,
        app: @finding.subject.app,
        link: link,
        facts: facts,
        signature: @finding.signature&.key
      }.compact
    end

    private

    sig { returns(String) }
    def id = @finding.subject.id

    sig { returns(T::Array[T::Hash[Symbol, String]]) }
    def facts
      [ { label: "Glass's score", value: "#{@finding.score.round} of 100" } ] +
        @detail.facts.first(FACTS_LIMIT - 1).map { |fact| { label: fact.label.truncate(80), value: fact.value.truncate(250) } }
    end

    # The finding, open in the console over the range it was seen in.
    sig { returns(T.nilable(String)) }
    def link
      origin = GlassHost.origin
      origin && "#{origin}/triage/#{id}?#{{ range: "#{@window.from.to_i}-#{@window.to.to_i}" }.to_query}"
    end
  end
end
