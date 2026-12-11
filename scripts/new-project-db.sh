#!/usr/bin/env bash
# =============================================================================
# new-project-db.sh — crée une database + un rôle scopé pour un projet
# sur le Postgres PARTAGÉ (shared-infra). Idempotent (check-before-create).
#
#   ./scripts/new-project-db.sh <projet> [password]
#   ex: ./scripts/new-project-db.sh projet_x
#
# Prérequis : le conteneur shared-postgres tourne (make infra-up).
# =============================================================================
set -euo pipefail

PROJECT="${1:?usage: new-project-db.sh <projet> [password] [ro_password]}"
PASS="${2:-$PROJECT}"              # défaut DEV : le mot de passe = le nom du projet
RO_PASS="${3:-${PROJECT}_ro}"      # mot de passe du rôle lecture-seule <projet>_ro
SUPER="${POSTGRES_SUPER_USER:-postgres}"

docker exec -i shared-postgres psql -v ON_ERROR_STOP=1 -U "$SUPER" <<SQL
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${PROJECT}') THEN
    CREATE ROLE ${PROJECT} LOGIN PASSWORD '${PASS}';
  END IF;
END \$\$;
SELECT 'CREATE DATABASE ${PROJECT} OWNER ${PROJECT}'
  WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '${PROJECT}')\gexec
GRANT ALL PRIVILEGES ON DATABASE ${PROJECT} TO ${PROJECT};
SQL

# Rôle lecture-seule <projet>_ro — la connexion DBeaver PROD par défaut (SELECT only, PLAN clarif).
# Exécuté DANS la DB du projet pour poser USAGE/SELECT + les default privileges sur les futures tables.
docker exec -i shared-postgres psql -v ON_ERROR_STOP=1 -U "$SUPER" -d "$PROJECT" <<SQL
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${PROJECT}_ro') THEN
    CREATE ROLE ${PROJECT}_ro LOGIN PASSWORD '${RO_PASS}';
  END IF;
END \$\$;
GRANT CONNECT ON DATABASE ${PROJECT} TO ${PROJECT}_ro;
GRANT USAGE ON SCHEMA public TO ${PROJECT}_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO ${PROJECT}_ro;
ALTER DEFAULT PRIVILEGES FOR ROLE ${PROJECT} IN SCHEMA public GRANT SELECT ON TABLES TO ${PROJECT}_ro;
SQL

echo "✅ DB + rôles '${PROJECT}' (rw) + '${PROJECT}_ro' (ro) prêts → postgres://${PROJECT}:${PASS}@localhost:5432/${PROJECT}"
