# typed: strict
# frozen_string_literal: true

# One of Triage's signatures (Triage::Signature) as think's embedding model
# places it: its vector, and the signature it is the same problem as
# (`cluster`: the label of the earliest one close enough, itself when none
# is). Triage::Kinship keeps and reads them; nothing else does.
class TriageSignature < ApplicationRecord
  extend T::Sig
  include HouseholdScoped

  validates :label, :family, :seen_at, presence: true
end
