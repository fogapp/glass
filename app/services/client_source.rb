# typed: strict
# frozen_string_literal: true

# The agents this Glass carries (clients/ruby, clients/node), as the digest
# each reports of its own source (`process.runtime.agent_digest`,
# docs/ingest-protocol.md): an app's vendored copy that reports another one
# was synced from an older Glass — or from none that said, when it reports
# none. Worked out once a process, from the files in the image: the same
# walk as the gem's Glass.source_digest and the Node client's sourceDigest.
module ClientSource
  extend T::Sig

  # The clients that say which copy they are, by the name they report as
  # `runtime.client`, and where this Glass keeps each one's source.
  DIRS = T.let({ "glass-ruby" => "clients/ruby/lib", "glass-node" => "clients/node/src" }.freeze, T::Hash[String, String])

  # The digest of the copy this Glass carries of `client`; nil for a client
  # that reports none (the Go agent is built, not vendored) or one whose
  # source is not in this image.
  sig { params(client: T.nilable(String)).returns(T.nilable(String)) }
  def self.digest(client)
    dir = DIRS[client.to_s]
    return nil if dir.nil?

    @digests ||= T.let({}, T.nilable(T::Hash[String, T.nilable(String)]))
    return @digests[dir] if @digests.key?(dir)

    @digests[dir] = of(Rails.root.join(dir).to_s)
  end

  sig { params(root: String).returns(T.nilable(String)) }
  def self.of(root)
    return nil unless File.directory?(root)

    paths = Dir.glob("**/*", base: root).select { |path| File.file?(File.join(root, path)) }.sort
    digest = Digest::SHA256.new
    paths.each { |path| digest << path << "\n" << File.binread(File.join(root, path)) << "\n" }
    digest.hexdigest.first(16)
  end
end
