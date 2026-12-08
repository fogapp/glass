# frozen_string_literal: true

# A machine asking to report to Glass (DeviceAuthorization): a code a person
# approves in the console, after which the machine collects an ingest key
# of its own, once.
class CreateDeviceAuthorizations < ActiveRecord::Migration[8.1]
  def change
    create_table :device_authorizations, id: :uuid do |t|
      t.references :household, type: :uuid, null: false, foreign_key: true
      t.string :user_code, null: false
      t.string :device_code_digest, null: false
      t.string :client, null: false
      t.string :device, null: false
      t.string :app_slug, null: false
      t.string :status, null: false, default: "pending"
      t.references :decided_by, type: :uuid, foreign_key: { to_table: :users }
      t.references :ingest_key, type: :uuid, foreign_key: true
      t.datetime :expires_at, null: false
      t.timestamps
    end
    add_index :device_authorizations, :user_code, unique: true
    add_index :device_authorizations, :device_code_digest, unique: true
  end
end
