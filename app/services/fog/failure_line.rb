# typed: strict
# frozen_string_literal: true

module Fog
  # The line a failed deploy's log says it died on: the first of the lines
  # reading as a failure — an error, an abort, a signal, a non-zero exit —
  # that the log ends on, or, when none does, the last line it wrote. It is what two apps' failed deploys
  # are compared by (Triage::Detectors::Deploys), so the wrapping fog and
  # the build tools add (a timestamp, a step's prefix, a colour code) is
  # taken off first.
  module FailureLine
    extend T::Sig

    FAILING = T.let(
      /error|fatal|abort|exception|panic|segmentation|core dumped|pure virtual|killed|terminat|exit(ed)? (code|status|with) [1-9]|failed|SIG[A-Z]{2,}/i,
      Regexp
    )
    # What fog and the build put before a line.
    PREFIX = T.let(/\A(\e\[[\d;]*m)*(\[?\d{4}-\d{2}-\d{2}[T ][\d:.]+Z?\]?\s*)?(#\d+\s+[\d.]+\s+)?(\[[\w\s:\/.-]+\]\s*)*/, Regexp)
    # Steps fog prints about itself, which say a deploy failed without
    # saying why.
    FOG_OWN = T.let(/\A(deploy|release|build)( phase| step)? (failed|aborted)\b/i, Regexp)
    MAX = 300

    sig { params(log: String).returns(T.nilable(String)) }
    def self.of(log)
      lines = log.lines.map { |line| line.gsub(/\e\[[\d;]*m/, "").sub(PREFIX, "").strip }.reject(&:empty?)
      failing = ->(index) { (line = lines[index]) && line.match?(FAILING) && !line.match?(FOG_OWN) }
      last = (lines.size - 1).downto(0).find { |index| failing.call(index) }
      return lines.last&.first(MAX) if last.nil?

      # The first of the failures the log ends on: "pure virtual method
      # called", not the "Aborted (core dumped)" that follows it.
      first = last
      first -= 1 while first.positive? && failing.call(first - 1)
      lines[first]&.first(MAX)
    end
  end
end
