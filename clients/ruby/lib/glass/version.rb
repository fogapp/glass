# frozen_string_literal: true

require "digest"

module Glass
  VERSION = "0.1.0"

  # Which copy of this library is running: 16 hex of a SHA-256 over every
  # file under lib/, each as its path from lib/ (sorted bytewise), a
  # newline, its bytes, a newline. An app vendors the gem (bin/sync-client)
  # and VERSION never moves, so this is how Glass tells a copy synced last
  # month from the one it carries itself — Glass works the same digest out
  # for its own clients/ruby (Triage's Client detector). nil when the files
  # cannot be read.
  def self.source_digest
    return @source_digest if defined?(@source_digest)

    @source_digest = begin
      root = File.expand_path("..", __dir__)
      paths = Dir.glob("**/*", base: root).select { |path| File.file?(File.join(root, path)) }.sort
      digest = Digest::SHA256.new
      paths.each { |path| digest << path << "\n" << File.binread(File.join(root, path)) << "\n" }
      digest.hexdigest[0, 16]
    rescue StandardError
      nil
    end
  end
end
