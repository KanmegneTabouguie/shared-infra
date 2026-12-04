-- shared-infra Postgres — 1er consommateur : Retrieva.
-- Exécuté UNE fois au premier démarrage du volume (docker-entrypoint-initdb.d).
-- Isolation : 1 database + 1 rôle scopé par projet. Creds DEV (jamais de la prod).
-- Pour ajouter d'autres projets : scripts/new-project-db.sh <projet>

CREATE ROLE retrieva LOGIN PASSWORD 'retrieva';
CREATE DATABASE retrieva OWNER retrieva;
GRANT ALL PRIVILEGES ON DATABASE retrieva TO retrieva;
