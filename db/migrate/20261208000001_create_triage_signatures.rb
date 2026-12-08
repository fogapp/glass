# frozen_string_literal: true

# Triage's signatures as think's embedding model places them (Triage::Kinship):
# each one's vector, and the earliest signature close enough to it to be the
# same problem in other words. A dictionary of text, worked out by
# EmbedSignaturesJob and read by Detectors::Shared — a pure function of the
# words and the model, so a lost row is only asked for again.
class CreateTriageSignatures < ActiveRecord::Migration[8.1]
  def change
    create_table :triage_signatures, id: :uuid do |t|
      t.references :household, type: :uuid, null: false, foreign_key: true
      t.string :label, null: false
      t.string :family, null: false
      t.string :model
      t.float :embedding, array: true
      # The label of the signature this one is the same problem as — itself
      # when none was close enough.
      t.string :cluster
      t.datetime :embedded_at
      t.datetime :seen_at, null: false
      t.timestamps
    end
    add_index :triage_signatures, %i[household_id label], unique: true
    add_column :app_settings, :triage_embedding_model, :string
  end
end
