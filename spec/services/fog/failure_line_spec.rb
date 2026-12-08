# typed: false
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Fog::FailureLine do
  it "is the first of the failures a log ends on, without fog's own word for it" do
    log = "#7 1.2 bundle exec rails assets:precompile\n#7 DONE 12.1s\n\e[31m2026-12-06T19:01:02Z pure virtual method called\e[0m\n" \
          "terminate called without an active exception\nAborted (core dumped)\nrelease phase failed: exit status 134\n"
    expect(described_class.of(log)).to eq("pure virtual method called")
  end

  it "takes an error earlier in the log when it ends with ordinary lines" do
    expect(described_class.of("Step 1\nERROR: could not resolve gitea\nretrying\nstill nothing\n")).to eq("ERROR: could not resolve gitea")
  end

  it "is the last line when nothing reads as a failure, and nothing for no log" do
    expect(described_class.of("one\ntwo\n")).to eq("two")
    expect(described_class.of("")).to be_nil
  end
end
