# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Triage::Signature do
  def shape(text) = described_class.shape(text)

  it "takes out what varies between two sayings of one message" do
    expect(shape("Upstream answered 503 for order 4411")).to eq("Upstream answered # for order #")
    expect(shape("No row 6f1c2a9e-1b2c-4d3e-8f90-123456789abc in wants")).to eq("No row <id> in wants")
    expect(shape("GET https://api.example.com/v1/items?id=3 timed out after 30.5s")).to eq("GET <url> timed out after #s")
    expect(shape("connect ECONNREFUSED 10.0.0.7:5432")).to eq("connect ECONNREFUSED <ip>")
    expect(shape("Couldn't find User with 'id'=42")).to eq("Couldn't find User with <…>=#")
    expect(shape("Errno::ENOENT: No such file - /storage/cache/ab/cd.json")).to eq("Errno::ENOENT: No such file - <path>")
    expect(shape("sent mail to ada@example.com")).to eq("sent mail to <email>")
    expect(shape("object 0x00007f3a2b1c9d40 freed")).to eq("object <hex> freed")
  end

  it "keeps a status said as one, so a 502 and a 503 stay two problems" do
    expect(shape("http 502")).to eq("http 502")
    expect(shape("HTTP 503 after 3 tries")).to eq("HTTP 503 after # tries")
    expect(shape("upstream status=500 in 1.2s")).to eq("upstream status=500 in #s")
    expect(shape("status code 404 for row 77")).to eq("status code 404 for row #")
    expect(shape("code: 429")).to eq("code: 429")
    expect(shape("http 9000")).to eq("http #")
    expect(described_class.of(described_class::Family::Error, "http 502"))
      .not_to eq(described_class.of(described_class::Family::Error, "http 503"))
  end

  it "keeps the words that name a thing: classes, models, versions in a name" do
    expect(shape("Faraday::TimeoutError")).to eq("Faraday::TimeoutError")
    expect(shape("utf8 and Qwen3 stay")).to eq("utf8 and Qwen3 stay")
    model = described_class.of(described_class::Family::Model, "think ggml-org/Qwen3.8-27B-GGUF:Q4_K_M")
    expect(model.text).to eq("think ggml-org/Qwen3.8-27B-GGUF:Q4_K_M")
    expect(shape("pure virtual method called")).to eq("pure virtual method called")
  end

  it "has none for a message with nothing left to say" do
    expect(described_class.of(described_class::Family::Log, "42")).to be_nil
    expect(described_class.of(described_class::Family::Log, "")).to be_nil
  end

  it "reads its label back, and keys it the way Devop stores it" do
    signature = described_class.of(described_class::Family::Log, "Upstream answered 503")
    expect(signature.to_s).to eq("log: Upstream answered #")
    expect(described_class.parse(signature.to_s)).to eq(signature)
    expect(described_class.parse("nonsense: x")).to be_nil
    # Pinned: Devop matches these keys as they are (devop's docs/submissions.md › Remedies).
    expect(signature.key).to eq("sig:#{Digest::SHA256.hexdigest('log: Upstream answered #').first(32)}")
    expect(signature.key).to match(/\Asig:[0-9a-f]{32}\z/)
  end
end
