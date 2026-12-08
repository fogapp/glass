# typed: strict
# frozen_string_literal: true

# The household's own models (think), connected on Glass's Integrations tab
# in fog, which sets THINK_URL and THINK_API_KEY: an OpenAI-compatible API at
# THINK_URL/v1 that answers from a machine in the house. Glass asks it one
# thing — where an embedding model places Triage's signatures
# (Triage::Kinship), so the same problem said in other words is found in
# two apps — and only from a background job: nothing a person reads waits
# on think, and without it Triage matches signatures word for word.
class ThinkClient
  extend T::Sig
  include UpstreamHttpClient
  include HouseholdUpstream

  sig { returns(T.nilable(ThinkClient)) }
  def self.from_env
    url = ENV["THINK_URL"].presence
    token = ENV["THINK_API_KEY"].presence
    url && token ? new(base_url: url, token: token) : nil
  end

  sig { override.returns(String) }
  def service_name = "think"

  # A model that has to be loaded first can take a while to answer.
  sig { returns(Integer) }
  def read_timeout = 120

  # The models think will answer for, by name.
  sig { returns(T::Array[String]) }
  def models
    body = http_json(:get, "#{base_url}/v1/models", read_timeout: 10).json_object!(error_class, service_name)
    Array(body["data"]).grep(Hash).map { |row| row["id"].to_s }.reject(&:empty?).uniq.sort
  end

  # A batch's vectors as JSON: a few thousand floats a text.
  EMBEDDINGS_MAX_BYTES = T.let(16 * 1024 * 1024, Integer)

  # One vector per text, in order.
  sig { params(texts: T::Array[String], model: String).returns(T::Array[T::Array[Float]]) }
  def embed(texts, model:)
    body = http_post_json("#{base_url}/v1/embeddings", body: { model: model, input: texts }, max_bytes: EMBEDDINGS_MAX_BYTES).json_object!(error_class, service_name)
    rows = Array(body["data"]).grep(Hash).sort_by { |row| row["index"].to_i }
    vectors = rows.map { |row| Array(row["embedding"]).map(&:to_f) }
    raise error_class, "think answered #{vectors.size} embeddings for #{texts.size} texts" unless vectors.size == texts.size && vectors.all?(&:any?)

    vectors
  end
end
