# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "rbconfig"

# A thread that cannot take its sampling signal in time — the machine
# stalled, the thread is starved — must cost samples, never the process.
# On 2026-12-24 it cost six apps their processes.
class StallTest < Minitest::Test
  include GlassTestSupport

  # What a stall looks like to the profiler, on demand: the one running
  # thread holds SIGPROF off for longer than Vernier's five seconds, then
  # lets the late signal in and carries on.
  STALL = <<~RUBY
    gem "vernier", ARGV.fetch(0) # the one this suite runs with, not the newest installed
    require "fiddle"
    require "glass"
    Glass.configure { |c| c.url = "http://glass.test"; c.api_key = "k"; c.autostart = false }
    clock = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
    spin = ->(seconds) { t = clock.call + seconds; nil while clock.call < t }
    types = [Fiddle::TYPE_INT, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP]
    mask = Fiddle::Function.new(Fiddle.dlopen(nil)["pthread_sigmask"], types, Fiddle::TYPE_INT)
    sigprof = "\\0".b * 128
    sigprof.setbyte((Signal.list["PROF"] - 1) / 8, 1 << ((Signal.list["PROF"] - 1) % 8))

    profiler = Glass::Profiler.new(Glass.config, Glass::Tracer.intervals)
    profiler.request({ "id" => "stall", "seconds" => 30, "hz" => 1000 })
    profiler.tick(clock.call)
    opened = profiler.running?
    spin.call(0.2)
    mask.call(0, sigprof, nil) # SIG_BLOCK
    spin.call(6)
    mask.call(1, sigprof, nil) # SIG_UNBLOCK
    back = clock.call
    spin.call(2)
    window = profiler.instance_variable_get(:@window)
    result = window&.collector&.stop
    late = result ? result.threads.values.sum { |t| t[:timestamps].count { |ns| ns > back * 1e9 } } : 0
    puts "opened=\#{opened} resumed=\#{late.positive?}"
  RUBY

  def test_a_stalled_thread_costs_samples_not_the_process
    skip "Linux only: the signal mask and the abort are Linux's" unless RUBY_PLATFORM.include?("linux")
    begin
      require "vernier"
    rescue LoadError
      skip "vernier not available"
    end
    safe = defined?(::Vernier::DROPS_LATE_SAMPLES) ? true : false
    lib = File.expand_path("../lib", __dir__)
    out, err, status = Open3.capture3(RbConfig.ruby, "-I", lib, "-e", STALL, Gem.loaded_specs.fetch("vernier").version.to_s)
    assert status.success?, "the host process died: #{status}\n#{err.lines.first(3).join}"
    assert_equal "opened=#{safe} resumed=#{safe}", out.strip
  end

  # The guard itself, on any platform.
  def test_no_window_opens_with_a_vernier_that_can_abort
    opened = 0
    collector = Class.new do
      define_method(:initialize) { |*, **| opened += 1 }
      def start = nil
      def stop = nil
    end
    unsafe = Module.new
    unsafe.const_set(:Collector, collector)
    with_vernier(unsafe, platform: "x86_64-linux") do
      configure_glass
      Glass.config.enabled[:profiling] = true
      profiler = Glass::Profiler.new(Glass.config, Glass::Tracer.intervals)
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_empty profiler.tick(now)
      refute profiler.running?, "no continuous window"
      profiler.request({ "id" => "now", "seconds" => 1 })
      assert_empty profiler.tick(now + 1)
      refute profiler.running?, "nor one that was asked for"
      assert_equal 0, opened
    end
  end

  private

  def with_vernier(mod, platform:)
    had = Object.const_defined?(:Vernier, false)
    real = Object.send(:remove_const, :Vernier) if had
    real_platform = RUBY_PLATFORM
    Object.const_set(:Vernier, mod)
    set_platform(platform)
    yield
  ensure
    set_platform(real_platform)
    Object.send(:remove_const, :Vernier)
    Object.const_set(:Vernier, real) if had
  end

  def set_platform(value)
    Object.send(:remove_const, :RUBY_PLATFORM)
    Object.const_set(:RUBY_PLATFORM, value)
  end
end
