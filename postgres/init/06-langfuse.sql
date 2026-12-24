-- shared-infra Postgres — Langfuse (self-host metadata DB; see the langfuse-selfhost repo).
-- Runs ONCE on first init of the pg_data volume (docker-entrypoint-initdb.d).
-- On an already-initialised volume, create it at runtime (idempotent):
--   ./scripts/new-project-db.sh langfuse "<LANGFUSE_DB_PASSWORD>"
--
-- Langfuse connects as role `langfuse` to its own DB (DATABASE_URL in langfuse-selfhost/.env)
-- and runs its own Prisma migrations on boot. Creds are DEV defaults only (prod password
-- lives in langfuse-selfhost/.env.prod.sops, NOT here).

CREATE ROLE langfuse LOGIN PASSWORD 'langfuse';
CREATE DATABASE langfuse OWNER langfuse;
GRANT ALL PRIVILEGES ON DATABASE langfuse TO langfuse;
