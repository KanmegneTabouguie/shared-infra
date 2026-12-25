#!/usr/bin/env bash
# =============================================================================
# new-clickhouse-db.sh — crée une database + un user scopé (rw) + un user ro pour un
# projet sur le ClickHouse PARTAGÉ (shared-infra). Idempotent (IF NOT EXISTS).
# C'est le pendant ClickHouse de new-project-db.sh (Postgres) — 1 instance, N databases.
#
#   ./scripts/new-clickhouse-db.sh <projet> [password] [ro_password]
#   ex: ./scripts/new-clickhouse-db.sh projet_x
#
# Prérequis : le ClickHouse PARTAGÉ tourne (OFF par défaut — c'est un profil) :
#   docker compose --profile clickhouse up -d clickhouse
# Admin creds = CLICKHOUSE_ADMIN_USER / CLICKHOUSE_ADMIN_PASSWORD (voir .env / .env.example).
#
# ⚠️  NE vise PAS le ClickHouse bundlé de Langfuse (langfuse-clickhouse) — il est privé à
#     Langfuse (schéma + migrations gérés par l'app). Ce script cible `shared-clickhouse`.
# =============================================================================
set -euo pipefail

PROJECT="${1:?usage: new-clickhouse-db.sh <projet> [password] [ro_password]}"
PASS="${2:-$PROJECT}"                 # défaut DEV : le mot de passe = le nom du projet
RO_PASS="${3:-${PROJECT}_ro}"
ADMIN_USER="${CLICKHOUSE_ADMIN_USER:-admin}"
ADMIN_PASS="${CLICKHOUSE_ADMIN_PASSWORD:-admin-dev-change-me}"

docker exec -i shared-clickhouse clickhouse-client \
  --user "$ADMIN_USER" --password "$ADMIN_PASS" --multiquery <<SQL
CREATE DATABASE IF NOT EXISTS ${PROJECT};

CREATE USER IF NOT EXISTS ${PROJECT} IDENTIFIED BY '${PASS}';
GRANT ALL ON ${PROJECT}.* TO ${PROJECT};

CREATE USER IF NOT EXISTS ${PROJECT}_ro IDENTIFIED BY '${RO_PASS}';
GRANT SELECT ON ${PROJECT}.* TO ${PROJECT}_ro;
SQL

echo "✅ ClickHouse DB + users '${PROJECT}' (rw) + '${PROJECT}_ro' (ro) prêts"
echo "   HTTP     : http://${PROJECT}:${PASS}@localhost:8123/?database=${PROJECT}"
echo "   app URL  : CLICKHOUSE_URL=http://shared-clickhouse:8123  CLICKHOUSE_USER=${PROJECT}  CLICKHOUSE_DB=${PROJECT}"
