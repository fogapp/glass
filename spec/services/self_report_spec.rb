# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe SelfReport do
  let(:household) { create_household }
  let(:config) { Struct.new(:url, :api_key).new(nil, nil) }

  around do |example|
    key = ENV.delete("GLASS_API_KEY")
    Rails.configuration.x.self_report = true
    example.run
  ensure
    Rails.configuration.x.self_report = false
    ENV["GLASS_API_KEY"] = key if key
  end

  before do
    allow(Glass).to receive(:config).and_return(config)
    allow(Glass).to receive(:connect) { |url:, api_key:| config.url = url; config.api_key = api_key }
  end

  it "connects this process to the key it keeps, once, and lets go when it is switched off" do
    described_class.enable!(household: household, url: "http://localhost:3004")
    setting = AppSetting.current
    expect(Glass).to have_received(:connect).with(url: "http://localhost:3004", api_key: setting.self_report_token).once

    described_class.apply(setting)
    expect(Glass).to have_received(:connect).once

    described_class.disable!(household: household)
    expect(Glass).to have_received(:connect).with(url: nil, api_key: nil)
  end

  it "lets go of a key revoked from the key list" do
    described_class.enable!(household: household, url: "http://glass")
    AppSetting.current.self_report_key.revoke!

    described_class.apply(AppSetting.current)
    expect(config.api_key).to be_nil
  end

  it "leaves an agent configured from the environment alone" do
    ENV["GLASS_API_KEY"] = "glass_ing_env"
    described_class.apply(AppSetting.current)
    expect(Glass).not_to have_received(:connect)
  ensure
    ENV.delete("GLASS_API_KEY")
  end

  it "never raises into the work it runs before" do
    allow(AppSetting).to receive(:cached).and_raise(ActiveRecord::ConnectionNotEstablished)
    expect { described_class.apply }.not_to raise_error
  end
end
