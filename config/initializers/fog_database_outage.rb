# typed: false
# frozen_string_literal: true

# While fog's Postgres is away for a moment (a restart, an upgrade, a host
# reboot), a request that can't reach the database answers 503 with
# Retry-After instead of 500. The error is still reported, and fog counts it
# against the outage (vendor/gems/fog-client, FogClient::DatabaseOutage).
require "fog_client/database_outage"
FogClient::DatabaseOutage.install(Rails.application)
