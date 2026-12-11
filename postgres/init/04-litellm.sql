-- shared-infra Postgres — LiteLLM (LLM gateway; key-auth + spend/budget tables).
-- Runs ONCE on first init of the pg_data volume (docker-entrypoint-initdb.d).
-- On an already-initialised volume, create it at runtime (idempotent):
--   docker exec shared-postgres psql -U postgres -c "CREATE DATABASE litellm;"
-- LiteLLM connects via DATABASE_URL as the SUPERUSER (postgres) — no dedicated role.
-- Without this DB the budget path fails with "400 No connected db".

CREATE DATABASE litellm OWNER postgres;
