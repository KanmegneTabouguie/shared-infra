-- shared-infra Postgres — Authentik (self-hosted IdP / SSO).
-- Runs ONCE on first init of the pg_data volume (docker-entrypoint-initdb.d).
-- On an already-initialised volume, create it at runtime (idempotent):
--   docker exec shared-postgres psql -U postgres -c "CREATE DATABASE authentik;"
-- Authentik connects as the SUPERUSER (AUTHENTIK_POSTGRESQL__USER=postgres) — no dedicated
-- role, just the database. It owns its own schema + runs its own migrations on boot.

CREATE DATABASE authentik OWNER postgres;
