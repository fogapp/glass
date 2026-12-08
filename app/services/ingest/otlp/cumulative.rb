# typed: strict
# frozen_string_literal: true

module Ingest
  module Otlp
    # OTLP's cumulative temporality — what most SDKs and every Prometheus
    # bridge send — is a running total since the series started. Glass
    # stores increments per window, so each total is answered with what it
    # added since the one before.
    #
    # Remembered in process memory, like RateLimiter's windows: a database
    # write per data point to decide one row would cost more than the row.
    # The price is the first total after Glass starts (or after a swap moves
    # the sender to the other replica): with nothing to subtract from, it is
    # only remembered — unless the series itself began within FRESH of it,
    # in which case all of it is new and it counts whole.
    class Cumulative
      extend T::Sig

      FRESH = 60.0
      # A total not seen for this long is forgotten: the next one starts over.
      TTL = 3_600.0
      LIMIT = 200_000

      Total = T.type_alias { T.any(Float, Histogram) }

      # A histogram's totals: by bucket key (an explicit bucket's position,
      # or an exponential bucket's index) under one layout — the explicit
      # bounds, or the exponential scale. A layout that changes cannot be
      # subtracted across.
      class Histogram < T::Struct
        const :layout, T.any(T::Array[Float], Integer)
        const :count, Integer
        const :sum, Float
        const :buckets, T::Hash[Integer, Integer]
      end

      class Seen < T::Struct
        const :start, Integer
        const :at, Float
        const :total, Total
      end

      @seen = T.let({}, T::Hash[T.untyped, Seen])
      @lock = T.let(Mutex.new, Mutex)

      class << self
        extend T::Sig

        sig { void }
        def reset!
          @lock.synchronize { @seen = {} }
        end

        # What `total` added since the last total of the same series, or nil
        # when there is nothing to tell it from.
        sig { params(key: T.untyped, start: Integer, at: Float, total: Total).returns(T.nilable(Total)) }
        def delta(key, start:, at:, total:)
          previous = @lock.synchronize do
            seen = @seen.delete(key)
            @seen[key] = Seen.new(start: start, at: at, total: total)
            @seen.shift while @seen.size > LIMIT
            seen
          end

          if previous.nil? || at - previous.at > TTL
            fresh = start.positive? && at - (start / 1e9) <= FRESH
            return fresh ? total : nil
          end
          # Restarted: a new start, or a total that went backwards. All of
          # this one is new.
          return total if previous.start != start

          subtract(total, previous.total)
        end

        private

        sig { params(total: Total, before: Total).returns(T.nilable(Total)) }
        def subtract(total, before)
          case total
          when Float
            return nil unless before.is_a?(Float)

            total >= before ? total - before : total
          when Histogram
            return nil unless before.is_a?(Histogram) && before.layout == total.layout
            return total if total.count < before.count

            buckets = total.buckets.to_h { |key, count| [ key, count - before.buckets.fetch(key, 0) ] }
            return total if buckets.values.any?(&:negative?)

            Histogram.new(layout: total.layout, count: total.count - before.count, sum: total.sum - before.sum,
              buckets: buckets.select { |_, count| count.positive? })
          end
        end
      end
    end
  end
end
