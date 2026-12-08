# typed: false
# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("lib/demo/generator")

# The AI page is built against the demo's gateway, so
# the stories it tells have to be there to be seen.
RSpec.describe Demo::Gateway do
  let(:household) { create_household }
  let(:context) { Query::Context.new(household) }
  let(:generator) { Demo::Generator.new(days: 3, output: nil) }

  before do
    Current.household = household
    create_app(household: household, slug: "hook")
    generator.send(:ensure_partitions)
    generator.send(:write_gateway, household)
  end

  def rows(from: generator.from, to: generator.now, **params)
    request = Query::Request.from_params({ "from" => from.to_f, "to" => to.to_f, "shape" => "table", "source" => "model_calls" }
      .merge(params.transform_keys(&:to_s)))
    Query::Runner.run(request, context)[:rows]
  end

  it "tells the story of a hot afternoon: every model writes slower, and nothing fails" do
    speed = ->(from, to) { rows(from: from, to: to, filter: "app:think tier:local tokens_out:>0 concurrent:0", compute: [ "p50(tokens_per_s)" ]).first["p50(tokens_per_s)"] }
    hot = speed.call(generator.now - 26.hours, generator.now - 23.5.hours)
    usual = speed.call(generator.now - 20.hours, generator.now)
    expect(hot).to be < usual * 0.8
  end

  it "tells the story of models putting each other out of memory" do
    loads = rows(filter: "app:think load:>0", compute: [ "count", "p50(load)" ]).first
    expect(loads["count"]).to be > 20
    expect(loads["p50(load)"]).to be > 2_000
  end

  it "tells the story of a release that made one model read faster" do
    small = "model:\"#{Demo::Gateway::SMALL.name}\""
    by_release = rows(filter: "app:think #{small}", group_by: [ "release" ], compute: [ "p50(prompt_per_s)" ], order: "p50(prompt_per_s)")
    expect(by_release.size).to eq(2)
    expect(by_release.last["p50(prompt_per_s)"]).to be > by_release.first["p50(prompt_per_s)"] * 1.3
  end

  it "gives no speed to a model that writes nothing, and says who asked" do
    embedder = rows(filter: "app:think purpose:embed", compute: [ "count", "p50(tokens_per_s)", "p50(prompt_per_s)" ]).first
    expect(embedder["count"]).to be > 50
    expect(embedder["p50(tokens_per_s)"]).to be_nil
    expect(embedder["p50(prompt_per_s)"]).to be > 1_000
    expect(rows(filter: "app:think", group_by: [ "@caller" ], compute: [ "count" ]).map { |row| row["@caller"] }).to include("aio", "hook", "net")
  end

  it "tells a call hook made twice: hook's side names the gateway as its provider" do
    asked = rows(filter: "app:hook provider:think", group_by: [ "purpose" ], compute: [ "count" ])
    expect(asked.map { |row| row["purpose"] }).to include("summarize_release")
    expect(rows(filter: "-provider:think,hook", compute: [ "uniq(app)" ]).first["uniq(app)"]).to eq(1)
  end

  it "reports the machine beside the calls: its gauges, and the energy each model used" do
    names = Telemetry::MetricSeries.pluck(:name)
    expect(names).to include("think.gpu.utilization", "think.gpu.in_use_bytes", "think.memory.pressure", "think.thermal", "think.energy")
  end
end
