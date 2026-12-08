# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe EmbedSignaturesJob do
  let(:household) { create_household }
  let(:hook) { create_app(household: household, slug: "hook") }

  around do |example|
    previous = ENV.to_h.slice("THINK_URL", "THINK_API_KEY")
    ENV.update("THINK_URL" => "http://think:8081", "THINK_API_KEY" => "tk_think")
    example.run
  ensure
    %w[THINK_URL THINK_API_KEY].each { |name| previous.key?(name) ? ENV[name] = previous[name] : ENV.delete(name) }
  end

  it "does nothing until a model is chosen" do
    expect(described_class.new.run_job).to eq("no embedding model chosen (Settings › Triage)")
  end

  it "asks think to place what Triage found over the last day" do
    household
    AppSetting.current.update!(triage_embedding_model: "qwen-embed")
    write_batch(hook, Array.new(6) { |index| wire_log("Upstream answered 503", at: Time.now - (index + 1) * 60, lvl: "error") })
    asked = nil
    stub_request(:post, "http://think:8081/v1/embeddings").with { |request| asked = JSON.parse(request.body) }
      .to_return(status: 200, body: { data: [ { index: 0, embedding: [ 0.1, 0.2 ] } ] }.to_json, headers: { "Content-Type" => "application/json" })

    expect(described_class.new.run_job).to eq("1 signatures seen, 1 placed by qwen-embed")
    expect(asked).to eq("model" => "qwen-embed", "input" => [ "log: Upstream answered #" ])
    expect(TriageSignature.sole).to have_attributes(household_id: household.id, cluster: "log: Upstream answered #")
  end
end
