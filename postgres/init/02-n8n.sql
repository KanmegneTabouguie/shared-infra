-- shared-infra Postgres — n8n (workflow automation).
-- Runs ONCE on first init of the pg_data volume (docker-entrypoint-initdb.d).
-- On an already-initialised volume, `make infra-up` creates it at runtime via
-- scripts/new-project-db.sh (idempotent) — this file is for fresh installs.
-- Creds are DEV defaults only (match N8N_DB_PASSWORD in .env).

CREATE ROLE n8n LOGIN PASSWORD 'n8n';
CREATE DATABASE n8n OWNER n8n;
GRANT ALL PRIVILEGES ON DATABASE n8n TO n8n;
