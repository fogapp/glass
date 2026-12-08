# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Triage::Kinship do
  let(:household) { create_household }
  let(:log) { Triage::Signature::Family::Log }

  # A pretend embedding model: each text's vector is the one named for it.
  let(:client) do
    vectors = {
      "log: Connection refused - connect(#) for <ip>" => [ 1.0, 0.0, 0.0 ],
      "log: connect ECONNREFUSED <ip>" => [ 0.97, 0.1, 0.0 ],
      "log: Upstream answered #" => [ 0.0, 1.0, 0.0 ],
      "model: think qwen" => [ 0.97, 0.1, 0.0 ]
    }
    instance_double(ThinkClient).tap do |fake|
      allow(fake).to receive(:embed) { |texts, model:| texts.map { |text| vectors.fetch(text) } }
    end
  end

  def sig(text, family = log) = Triage::Signature.new(family: family, text: text)

  it "places each signature with the earliest close enough to it, and leaves a model's name with models" do
    refused = sig("Connection refused - connect(#) for <ip>")
    econn = sig("connect ECONNREFUSED <ip>")
    upstream = sig("Upstream answered #")
    model = sig("think qwen", Triage::Signature::Family::Model)

    expect(described_class.learn(household, [ refused ], client: client, model: "embed")).to eq(1)
    expect(described_class.learn(household, [ refused, econn, upstream, model ], client: client, model: "embed")).to eq(3)

    AppSetting.current.update!(triage_embedding_model: "embed")
    expect(described_class.heads(household, [ refused, econn, upstream, model ])).to eq(
      refused => refused, econn => refused, upstream => upstream, model => model
    )
    # Nothing new: nothing asked of think.
    expect(described_class.learn(household, [ refused ], client: client, model: "embed")).to eq(0)
  end

  it "places everything again for another model, and reads nothing placed by the last" do
    described_class.learn(household, [ sig("Upstream answered #") ], client: client, model: "old")
    AppSetting.current.update!(triage_embedding_model: "embed")
    expect(described_class.heads(household, [ sig("Upstream answered #") ])).to eq({})

    expect(described_class.learn(household, [], client: client, model: "embed")).to eq(1)
    expect(TriageSignature.sole).to have_attributes(model: "embed", cluster: "log: Upstream answered #")
  end
end
