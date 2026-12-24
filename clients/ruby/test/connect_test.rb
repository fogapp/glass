# frozen_string_literal: true

require_relative "test_helper"

# Glass.connect: a key decided after boot, a key taken away, and a key
# replaced after the old one was refused.
class ConnectTest < Minitest::Test
  include GlassTestSupport

  def test_a_process_configured_by_nothing_becomes_live
    Glass.reset!
    sender = FakeSender.new
    Glass.config.sender = sender
    refute Glass.enabled?

    Glass.connect(url: "http://glass.test", api_key: "glass_ing_later")
    assert Glass.enabled?
    Glass.start
    Glass.increment("hits")
    Glass.flush(timeout: 1)
    refute_empty sender.bodies
  end

  def test_nil_stops_it
    configure_glass
    Glass.transport.start
    Glass.connect(url: nil, api_key: nil)
    refute Glass.enabled?
    assert_nil Glass.increment("hits")
  end

  def test_a_new_key_resumes_an_agent_a_401_halted
    sender = configure_glass(status: 401)
    Glass.config.autostart = false
    transport = Glass.transport.start
    Glass.increment("hits")
    Glass.flush(timeout: 1)
    refute Glass.enabled?, "a 401 halts the agent"

    sender.respond_with(status: 202, body: '{"accepted":1}')
    Glass.connect(url: "http://glass.test", api_key: "glass_ing_new")
    assert Glass.enabled?
    refute_same transport, Glass.transport, "the halted transport is not reused"
    assert Glass.transport.running?, "a process that was sending goes on sending"
    refute transport.running?
  end
end
