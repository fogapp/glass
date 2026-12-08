# typed: strict
# frozen_string_literal: true

module Ingest
  # One request, end to end: parse, write, account. The controller decides
  # what HTTP says about it.
  module Receiver
    extend T::Sig

    class Result < T::Struct
      const :accepted, Integer
      const :skipped, Integer
      # Records whose timestamp was unbelievable and were stamped on arrival.
      const :skewed, Integer
    end

    # A glass-ingest/1 body.
    sig { params(key: IngestKey, text: String, now: Time).returns(Result) }
    def self.call(key:, text:, now: Time.now.utc)
      app = T.must(key.app)
      deliver(key: key, batches: [ Batch.parse(app: app, text: text, now: now) ], now: now)
    end

    # Metrics from a sender that speaks a standard (InfluxDB line protocol,
    # OTLP) rather than glass-ingest/1: per sending process, its header and
    # the window its points were folded into. They become a batch each, as
    # if that process's agent had sent them — the same builders, the same
    # writer, and the same heartbeat.
    sig { params(key: IngestKey, senders: T::Array[[ Batch::Header, Window ]], now: Time).returns(Result) }
    def self.metrics(key:, senders:, now: Time.now.utc)
      app = T.must(key.app)
      batches = senders.map do |header, window|
        batch = Batch.new(app: app, header: header, clock: Clock.new(now: now))
        window.records.each { |record| batch.add_record(record) }
        batch
      end
      deliver(key: key, batches: batches, now: now)
    end

    sig { params(key: IngestKey, batches: T::Array[Batch], now: Time).returns(Result) }
    def self.deliver(key:, batches:, now:)
      app = T.must(key.app)
      batches.each { |batch| Writer.write!(app, batch) }
      accepted = batches.sum(&:accepted)
      RateLimiter.charge(key.id, accepted, now: now.to_i)
      key.record_use!
      app.record_seen!(now: now.in_time_zone)
      Result.new(accepted: accepted, skipped: batches.sum(&:skipped), skewed: batches.sum { |batch| batch.clock.skewed })
    end
    private_class_method :deliver
  end
end
