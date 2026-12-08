# typed: strict
# frozen_string_literal: true

# A machine asking to report to Glass without anyone copying a key: think on
# a Mac, say. It asks for a code (OAuth's device authorization, RFC 8628, in
# shape): the machine keeps a long device code to itself and shows a person a
# short user code and the console's page for it. A signed-in admin approves
# it there, and the machine, asking with its device code, collects an ingest
# key of its own for the app it named — minted then, shown once, and named
# for the machine, so it's revoked without touching any other.
class DeviceAuthorization < ApplicationRecord
  extend T::Sig

  # How long a code waits for a person, and how often the machine may ask.
  LIFETIME = T.let(10.minutes, ActiveSupport::Duration)
  INTERVAL = 5

  # No vowels (no words), and no 0/O or 1/I to misread.
  ALPHABET = T.let("BCDFGHJKLMNPQRSTVWXZ".chars.freeze, T::Array[String])

  DEVICE_PREFIX = "glass_dev_"

  STATUSES = T.let(%w[pending approved denied redeemed].freeze, T::Array[String])

  belongs_to :household
  belongs_to :decided_by, class_name: "User", optional: true
  belongs_to :ingest_key, optional: true

  validates :client, :device, presence: true, length: { maximum: 80 }
  validates :app_slug, presence: true, length: { maximum: 80 }
  validates :status, inclusion: { in: STATUSES }

  # A new code, and the device code that collects its key, which exists only
  # here.
  sig { params(household: Household, client: String, device: String, app_slug: String).returns([ DeviceAuthorization, String ]) }
  def self.start!(household:, client:, device:, app_slug:)
    device_code = "#{DEVICE_PREFIX}#{SecureRandom.hex(24)}"
    record = create!(household: household, client: client, device: device, app_slug: app_slug.strip.downcase,
      user_code: unique_user_code, device_code_digest: DigestedToken.digest(device_code), expires_at: LIFETIME.from_now)
    [ record, device_code ]
  end

  sig { returns(String) }
  def self.unique_user_code
    loop do
      raw = Array.new(8) { ALPHABET.fetch(SecureRandom.random_number(ALPHABET.length)) }.join
      code = "#{raw[0, 4]}-#{raw[4, 4]}"
      return code unless exists?(user_code: code)
    end
  end

  # A user code as a person types it: any case, with or without its dash.
  sig { params(code: String).returns(String) }
  def self.normalize(code)
    raw = code.upcase.gsub(/[^A-Z]/, "")
    raw.length == 8 ? "#{raw[0, 4]}-#{raw[4, 4]}" : raw
  end

  sig { params(household: Household, code: String).returns(T.nilable(DeviceAuthorization)) }
  def self.for_person(household, code) = where(household: household).find_by(user_code: normalize(code))

  sig { params(device_code: String).returns(T.nilable(DeviceAuthorization)) }
  def self.for_device(device_code)
    return nil unless device_code.start_with?(DEVICE_PREFIX)

    find_by(device_code_digest: DigestedToken.digest(device_code))
  end

  sig { returns(T::Boolean) }
  def expired? = expires_at < Time.current

  sig { returns(T::Boolean) }
  def pending? = status == "pending" && !expired?

  # The app it would report as, when there is one yet.
  sig { returns(T.nilable(App)) }
  def app = T.must(household).apps.find_by(slug: app_slug)

  sig { params(user: User).void }
  def approve!(user)
    raise ArgumentError, "this code is no longer waiting" unless pending?

    update!(status: "approved", decided_by: user)
  end

  sig { params(user: User).void }
  def deny!(user)
    raise ArgumentError, "this code is no longer waiting" unless pending?

    update!(status: "denied", decided_by: user)
  end

  # The key, once, for an approved code: minted now, for the app it named
  # (made when the household has no such app yet), and named for the machine.
  sig { returns(T.nilable(String)) }
  def redeem!
    with_lock do
      return nil unless status == "approved"

      target = app || App.create!(household: household, name: app_slug, slug: app_slug)
      generated = IngestKey.generate(app: target, name: "#{client} on #{device}".truncate(80))
      raise ActiveRecord::RecordInvalid, generated.record unless generated.record.persisted?

      update!(status: "redeemed", ingest_key: generated.record)
      generated.token
    end
  end
end
