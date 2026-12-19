# frozen_string_literal: true

# Why an incident closed: its monitor recovered, was turned off, or the
# issue Devop kept for it was resolved. Incidents of monitors already turned
# off are closed here: nothing evaluates a disabled monitor, so they were
# left open, in alert, for good.
class IncidentsClosedReason < ActiveRecord::Migration[8.1]
  def up
    add_column :incidents, :closed_reason, :string
    execute <<~SQL.squish
      UPDATE incidents SET closed_reason = 'recovered' WHERE closed_at IS NOT NULL
    SQL
    execute <<~SQL.squish
      UPDATE incidents SET closed_at = COALESCE(monitors.last_evaluated_at, now()), closed_reason = 'monitor_disabled'
      FROM monitors WHERE incidents.monitor_id = monitors.id AND incidents.closed_at IS NULL AND NOT monitors.enabled
    SQL
    execute <<~SQL.squish
      UPDATE monitors SET state = 'no_data', pending_since = NULL WHERE NOT enabled AND state = 'alert'
    SQL
  end

  def down
    remove_column :incidents, :closed_reason
  end
end
