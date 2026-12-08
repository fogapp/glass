# frozen_string_literal: true

# A person's picture is fog's (fog:docs/signin-contract.md › Profile): the
# address fog states at each sign-in, drawn with a plain <img>, never copied.
class UsersAvatarUrl < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :avatar_url, :string
  end
end
