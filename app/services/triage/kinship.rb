# typed: strict
# frozen_string_literal: true

module Triage
  # Which signatures are the same problem in other words: a Ruby app's
  # "Connection refused - connect(2) for <ip>" and a Node app's "connect
  # ECONNREFUSED <ip>", a timeout two HTTP libraries name differently. An
  # embedding model (think's, chosen in Settings › Triage) places each
  # signature; one close enough to an earlier one joins it, and the earliest
  # is the name of the problem — so a shared finding keeps its id as other
  # sayings join it.
  #
  # Learning is EmbedSignaturesJob's, in the background: nothing a person
  # reads waits on think, and Triage works without it, matching signatures
  # word for word. Reading (`heads`) is a lookup.
  module Kinship
    extend T::Sig

    # How close two vectors must be (cosine) to be one problem: high, so a
    # finding that says two apps share a problem is not a guess.
    THRESHOLD = 0.9
    BATCH = 16
    # The most signatures embedded in one run: a backlog is worked through
    # run by run, not in one long call.
    MAX_PER_RUN = 160

    # Each signature's head — the earliest signature it is the same problem
    # as — under the model chosen now; a signature not placed yet is
    # missing, and is its own.
    sig { params(household: Household, signatures: T::Array[Signature]).returns(T::Hash[Signature, Signature]) }
    def self.heads(household, signatures)
      model = AppSetting.cached.triage_embedding_model.presence
      return {} if model.nil? || signatures.empty?

      by_label = signatures.index_by(&:to_s)
      TriageSignature.where(household_id: household.id, label: by_label.keys, model: model).where.not(cluster: nil)
        .pluck(:label, :cluster).each_with_object({}) do |(label, cluster), heads|
          head = Signature.parse(cluster.to_s)
          signature = by_label[label]
          heads[signature] = head if signature && head
        end
    end

    # Notes `signatures` as seen and places those the model has not: their
    # vectors from think, then each one's head. Returns how many it placed.
    sig { params(household: Household, signatures: T::Array[Signature], client: ThinkClient, model: String).returns(Integer) }
    def self.learn(household, signatures, client:, model:)
      note(household, signatures)
      pending = TriageSignature.where(household_id: household.id).where("model IS DISTINCT FROM ? OR embedding IS NULL", model)
        .order(:created_at, :label).limit(MAX_PER_RUN).to_a
      pending.each_slice(BATCH) do |batch|
        vectors = client.embed(batch.map(&:label), model: model)
        batch.zip(vectors).each do |row, vector|
          row.update!(embedding: vector, model: model, cluster: nil, embedded_at: Time.current)
        end
      end
      place(household, model)
      pending.size
    end

    sig { params(household: Household, signatures: T::Array[Signature]).void }
    def self.note(household, signatures)
      return if signatures.empty?

      now = Time.current
      rows = signatures.uniq.map do |signature|
        { household_id: household.id, label: signature.to_s, family: signature.family.serialize, seen_at: now, created_at: now, updated_at: now }
      end
      TriageSignature.upsert_all(rows, unique_by: %i[household_id label], update_only: %i[seen_at]) # rubocop:disable Rails/SkipsModelValidations
    end
    private_class_method :note

    # Gives every embedded signature without a head one, oldest first: the
    # head of the closest placed signature it may be compared with, when
    # that is close enough, else itself.
    sig { params(household: Household, model: String).void }
    def self.place(household, model)
      rows = TriageSignature.where(household_id: household.id, model: model).where.not(embedding: nil).order(:created_at, :label).to_a
      placed = rows.select(&:cluster)
      rows.reject(&:cluster).each do |row|
        best = placed.select { |other| comparable?(row.family, other.family) }
          .max_by { |other| cosine(T.cast(row.embedding, T::Array[Float]), T.cast(other.embedding, T::Array[Float])) }
        close = best && cosine(T.cast(row.embedding, T::Array[Float]), T.cast(best.embedding, T::Array[Float])) >= THRESHOLD
        row.update!(cluster: close && best ? best.cluster : row.label)
        placed << row
      end
    end
    private_class_method :place

    # A model's name is only ever the same as another model's name; a log
    # line, an error and a deploy's last words can be one problem.
    sig { params(one: String, other: String).returns(T::Boolean) }
    def self.comparable?(one, other)
      model = Signature::Family::Model.serialize
      (one == model) == (other == model)
    end
    private_class_method :comparable?

    sig { params(one: T::Array[Float], other: T::Array[Float]).returns(Float) }
    def self.cosine(one, other)
      return 0.0 unless one.size == other.size

      dot = one.zip(other).sum { |a, b| a * T.must(b) }
      norms = Math.sqrt(one.sum { |a| a * a }) * Math.sqrt(other.sum { |b| b * b })
      norms.zero? ? 0.0 : dot / norms
    end
  end
end
