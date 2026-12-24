# frozen_string_literal: true

# Glass reporting itself without an environment variable: the ingest key it
# minted for its own app, kept (encrypted) beside the URL it reaches itself
# at, so every process can connect its agent (SelfReport).
class AppSettingsSelfReport < ActiveRecord::Migration[8.1]
  def change
    add_reference :app_settings, :self_report_key, type: :uuid, foreign_key: { to_table: :ingest_keys, on_delete: :nullify }
    add_column :app_settings, :self_report_token, :text
    add_column :app_settings, :self_report_url, :string
  end
end
