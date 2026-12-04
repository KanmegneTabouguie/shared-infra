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

PROJECT="${1:?usage: new-project-db.sh <projet> [password]}"
PASS="${2:-$PROJECT}"            # défaut DEV : le mot de passe = le nom du projet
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

echo "✅ DB + rôle '${PROJECT}' prêts → postgres://${PROJECT}:${PASS}@localhost:5432/${PROJECT}"
