# typed: false
# frozen_string_literal: true

module Demo
  # A pretend model gateway for the pretend fleet: one Mac that runs a few
  # local models behind one API, answers the apps of the house, passes what
  # it cannot run to a frontier provider, and reports every call it answers
  # with the model server's own account of its time — and the machine's
  # gauges beside them. It is what the AI page is built against.
  #
  # Four stories are written in, because a page that has only ever shown a
  # healthy machine cannot be judged:
  #
  #   - a hot afternoon: for two and a half hours yesterday the machine ran
  #     hot and every model wrote at two thirds of its speed. Nothing
  #     failed; only the thermal gauge says why.
  #   - not enough memory for everything: the two big models do not fit
  #     with the rest, so asking for one puts another out, and the next
  #     call to that one waits for it to load.
  #   - a release that changed how a model is loaded: two days ago the
  #     small model began reading prompts half again as fast, under a new
  #     release and a new settings fingerprint.
  #   - one model, one seat: a call that arrives while its model is
  #     answering waits its turn, and one that shares the machine with
  #     another model's call writes slower.
  #
  # And the same call told twice: hook asks the gateway to summarise, and
  # reports its own side — provider `think`, why it asked, how long it
  # waited — while the gateway reports which model answered.
  module Gateway
    SPEC = Harness::Spec.new(slug: "think", name: "Think").freeze
    PROCESS = "think"
    HOST = "studio.local"

    # speed: output tokens a second; read: prompt tokens a second; share of
    # calls; median output and prompt tokens; ms to load; bytes resident.
    Served = Struct.new(:name, :engine, :kind, :speed, :read, :share, :out, :prompt, :load, :bytes, :watts, keyword_init: true)
    MODELS = [
      Served.new(name: "ggml-org/Qwen3.8-27B-GGUF:Q4_K_M", engine: "llama.cpp", kind: :chat, speed: 40, read: 430, share: 0.26,
        out: 520, prompt: 2_600, load: 9_400, bytes: 17.2e9, watts: 62),
      Served.new(name: "ISTA-DASLab/DeepSeek-V4.1-Flash-GGUF:IQ2_XS", engine: "llama.cpp", kind: :chat, speed: 67, read: 820, share: 0.36,
        out: 160, prompt: 4_800, load: 6_100, bytes: 11.4e9, watts: 48),
      Served.new(name: "Qwen/Qwen3-Embedding-4B-GGUF:Q8_0", engine: "llama.cpp", kind: :embed, speed: 0, read: 5_800, share: 0.26,
        out: 0, prompt: 2_300, load: 2_200, bytes: 4.3e9, watts: 35),
      Served.new(name: "mlx-community/gemma-3n-E4B-it-4bit", engine: "mlx", kind: :chat, speed: 96, read: 1_400, share: 0.12,
        out: 90, prompt: 700, load: 3_100, bytes: 3.6e9, watts: 28)
    ].freeze
    SMALL = MODELS[1]
    # What the machine can hold resident at once: not all four.
    MEMORY = 34e9
    FRONTIER_MODEL = "anthropic/claude-opus-5.5"
    CALLERS = { "aio" => 0.42, "hook" => 0.2, "key:claude-code" => 0.23, "net" => 0.15 }.freeze
    ASKED = { "summarize_release" => 0.5, "classify_want" => 0.35, "title" => 0.15 }.freeze

    def write_gateway(household)
      say "#{SPEC.name}…"
      app = ensure_app(household, SPEC)
      hook = App.unscoped.find_by(household_id: household.id, slug: "hook")
      @hot = (@now - 26 * 3600)..(@now - 23.5 * 3600)
      @retuned = @now - 2 * 86_400
      @gateway_series = series_store
      @resident_at = {}
      releases = [ [ @from - 86_400, Digest::SHA1.hexdigest("think-a")[0, 7] ], [ @retuned, Digest::SHA1.hexdigest("think-b")[0, 7] ] ]

      batch = batch_for(app, SPEC, PROCESS, nil)
      batch.add_record("t" => "marker", "ts" => @retuned.to_f, "kind" => "deploy", "title" => "Updated to #{releases.last[1]}",
        "attrs" => { "release" => releases.last[1] })
      batch.markers.each { |row| row[:release] = row[:attrs]["release"] }
      flush(app, batch)

      write_gateway_calls(app, hook, releases)
      write_gateway_gauges
      write_series(app, @gateway_series)
      write_gateway_process(app, releases)
    end

    private

    def write_gateway_calls(app, hook, releases)
      batches = Hash.new { |hash, release| hash[release] = gateway_batch(app, release) }
      hook_batch = hook && batch_for(hook, Fleet::HOOK, "worker", nil)
      resident = {} # model → last used, oldest first
      free_at = Hash.new(0.0) # model → when its seat is free
      busy = [] # [until, model] of calls in flight

      minute = Time.at(@from.to_i - @from.to_i % 60).utc
      while minute < @now
        poisson(1.3 * activity(minute)).times.map { minute.to_f + @rng.rand * 60 }.sort.each do |at|
          next if at >= @now.to_f

          caller = weighted(CALLERS.keys) { |name| CALLERS[name] }
          release = release_at(releases, Time.at(at))
          if caller == "key:claude-code" && @rng.rand < 0.12
            batches[release].add_record(frontier_call(at, caller))
            next
          end
          model = caller == "net" ? MODELS[2] : weighted(MODELS, &:share)
          busy.reject! { |ends, _| ends <= at }
          call = local_call(at, model, caller, resident:, free_at:, others: busy.count { |_, name| name != model.name })
          busy << [ at + call["dur"] / 1000.0, model.name ] if call["status"] == "ok"
          @resident_at[at.to_i - at.to_i % 300] = resident.keys.sum { |name| MODELS.find { |m| m.name == name }.bytes }
          batches[release].add_record(call)
          gateway_measure(call, model)
          hook_batch&.add_record(asked_by_hook(at, call)) if caller == "hook" && model.kind == :chat
        end
        minute += 60
      end
      batches.each_value { |each| flush(app, each) }
      flush(hook, hook_batch) if hook_batch
    end

    def gateway_batch(app, release)
      header = Ingest::Batch::Header.new(kind: PROCESS, host: HOST, pid: 1, release: release, started_at: nil, runtime: {}, dropped: {})
      Ingest::Batch.new(app: app, header: header, clock: Ingest::Clock.new(now: @now, max_past: 400.days))
    end

    # One call a local model answered: it waits for its model's seat, loads
    # the model if something put it out, reads the prompt, writes.
    def local_call(at, model, caller, resident:, free_at:, others:)
      time = Time.at(at)
      retuned = model == SMALL && time >= @retuned
      fingerprint = Digest::MD5.hexdigest("#{model.name}#{retuned}")[0, 12]
      base = { "t" => "llm", "ts" => at, "provider" => model.engine, "model" => model.name, "served" => model.name, "tier" => "local",
               "purpose" => model.kind == :embed ? "embed" : "turn", "route" => "door:house", "cost" => 0.0, "cost_src" => "free" }
      if @rng.rand < 0.006
        return base.merge("dur" => lognormal(2.4, 0.4).round(2), "status" => "error", "error" => "invalid_request",
          "attrs" => { "caller" => caller, "fingerprint" => fingerprint })
      end

      queue = [ free_at[model.name] - at, 0 ].max * 1000.0
      load = 0.0
      unless resident.key?(model.name)
        load = lognormal(model.load, 0.2)
        resident.delete(resident.keys.first) while resident.keys.sum { |name| MODELS.find { |m| m.name == name }.bytes } + model.bytes > MEMORY
      end
      resident.delete(model.name)
      resident[model.name] = at

      hot = @hot.cover?(time)
      slowed = (hot ? 0.64 : 1.0) / (1 + 0.42 * others)
      fresh = lognormal(model.prompt, 0.7).round.clamp(12, 60_000)
      cached = model.kind == :chat && @rng.rand < 0.7 ? (fresh * @rng.rand(0.5..0.95)).round : 0
      fresh -= cached
      prompt = fresh / (model.read * (retuned ? 1.55 : 1.0) * slowed) * 1000.0 * lognormal(1, 0.12)
      cut = model.kind == :chat && @rng.rand < 0.05
      out = model.kind == :embed ? 0 : (cut ? 1_024 : lognormal(model.out, 0.7).round.clamp(4, 1_023))
      decode = model.kind == :embed ? 0.0 : out / (model.speed * slowed * lognormal(1, 0.06)) * 1000.0
      gateway = lognormal(0.9, 0.3)
      stream = model.kind == :chat && @rng.rand < 0.72
      free_at[model.name] = at + (queue + load + prompt + decode) / 1000.0
      joules = (prompt * 0.8 + decode) / 1000.0 * model.watts * (hot ? 1.1 : 1.0)

      base.merge(
        "dur" => (queue + load + prompt + decode + gateway).round(1), "ttft" => stream ? (queue + load + prompt + gateway).round(1) : nil,
        "itl_p95" => stream ? (1000.0 / (model.speed * slowed) * 2.2).round(1) : nil,
        "queue_ms" => queue.round(1), "load_ms" => load.round(1), "prompt_ms" => prompt.round(1), "decode_ms" => decode.round(1),
        "concurrent" => others, "stream" => stream, "in" => fresh, "cache_read" => cached, "out" => out,
        "stop" => model.kind == :embed ? nil : (cut ? "length" : (@rng.rand < 0.08 ? "tool_calls" : "stop")), "status" => "ok",
        "attrs" => { "caller" => caller, "fingerprint" => fingerprint, "gateway_ms" => gateway.round(2), "joules" => joules.round(1) }
      ).compact
    end

    # What this machine could not answer went to a provider, as the caller.
    def frontier_call(at, caller)
      out = lognormal(700, 0.7).round.clamp(20, 8_000)
      context = lognormal(38_000, 0.5).round
      ttft = lognormal(1_900, 0.4)
      {
        "t" => "llm", "ts" => at, "provider" => "openrouter", "model" => FRONTIER_MODEL, "served" => FRONTIER_MODEL, "tier" => "frontier",
        "route" => "house:#{caller}", "dur" => (ttft + out / 78.0 * 1000).round(1), "ttft" => ttft.round(1), "stream" => true,
        "in" => (context * 0.08).round, "cache_read" => (context * 0.92).round, "out" => out,
        "cost" => (context * 0.08 * 5e-6 + context * 0.92 * 0.5e-6 + out * 25e-6).round(5), "cost_src" => "reported", "stop" => "end_turn",
        "status" => "ok", "attrs" => { "caller" => caller, "caller_kind" => "key" }
      }
    end

    # The asker's side of a call the gateway also reports: what hook
    # wanted it for, and how long hook waited.
    def asked_by_hook(at, call)
      {
        "t" => "llm", "ts" => at - 0.004, "provider" => SPEC.slug, "model" => "chat", "tier" => "local",
        "purpose" => weighted(ASKED.keys) { |name| ASKED[name] }, "dur" => (call["dur"] + lognormal(6, 0.4)).round(1),
        "in" => call["in"].to_i + call["cache_read"].to_i, "out" => call["out"].to_i, "status" => call["status"],
        "error" => call["error"], "cost" => 0.0, "cost_src" => "free"
      }.compact
    end

    # What the gateway derives from a call as metrics, tagged by model.
    def gateway_measure(call, model)
      return unless call["status"] == "ok"

      tags = { "model" => model.name, "engine" => model.engine, "via" => "house" }
      add_cell(@gateway_series, [ "think.energy", "dist", "J", tags ], call["ts"], call["attrs"]["joules"])
      add_cell(@gateway_series, [ "think.load", "dist", "ms", tags ], call["ts"], call["load_ms"]) if call["load_ms"].to_f.positive?
    end

    def write_gateway_gauges
      held = 0.0
      resident = lambda do |time|
        held = @resident_at.fetch(time.to_i - time.to_i % 300, held)
      end
      hot = ->(time) { @hot.cover?(time) }
      gauge_cells(@gateway_series, [ "think.gpu.utilization", "gauge", nil, {} ]) do |t|
        [ 6 + 78 * activity(t) * (0.7 + 0.3 * Math.sin(t.to_f / 530).abs) + (hot.call(t) ? 14 : 0), 100 ].min
      end
      gauge_cells(@gateway_series, [ "think.gpu.in_use_bytes", "gauge", nil, {} ]) { |t| resident.call(t) + 1.1e9 }
      gauge_cells(@gateway_series, [ "think.memory.pressure", "gauge", nil, {} ]) { |t| resident.call(t) > 31e9 ? 2 : 1 }
      gauge_cells(@gateway_series, [ "think.thermal", "gauge", nil, {} ]) { |t| hot.call(t) ? 2 : (activity(t) > 0.8 ? 1 : 0) }
    end

    def write_gateway_process(app, releases)
      header = Ingest::Batch::Header.new(kind: PROCESS, host: HOST, pid: 1, release: releases.last[1], started_at: releases.last[0] + 20,
        runtime: { "go" => "1.27.3", "agent" => "0.1.0", "client" => "glass-go" }, dropped: {})
      Telemetry::AgentProcess.where(app_id: app.telemetry_id, host: header.host).delete_all
      Ingest::Heartbeat.beat!(app, header, records: 0, now: Time.now.utc)
      app.update_columns(first_seen_at: @from, last_seen_at: Time.current)
    end
  end
end
