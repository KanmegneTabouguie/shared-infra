-- shared-infra Postgres — Odoo (HR/ERP, opt-in `hr`/`erp` profile).
-- Runs ONCE on first init of the pg_data volume (docker-entrypoint-initdb.d).
-- On an already-initialised volume, create it at runtime (idempotent):
--   docker exec shared-postgres psql -U postgres -c "CREATE ROLE odoo LOGIN PASSWORD 'odoo' CREATEDB;"
--
-- Odoo connects as role `odoo` and CREATES/MANAGES ITS OWN database(s) via its DB manager,
-- so the role needs CREATEDB (unlike retrieva/n8n which own one pre-created DB). We do NOT
-- pre-create the `odoo` database here — Odoo creates it on first boot. Creds are DEV defaults
-- only (match ODOO_DB_PASSWORD in .env).

CREATE ROLE odoo LOGIN PASSWORD 'odoo' CREATEDB;
