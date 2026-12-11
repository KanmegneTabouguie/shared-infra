# Démarrage

## Prérequis

- **Docker Desktop** (Apple Silicon) en cours d'exécution.
- **Make** (fourni avec les Command Line Tools de macOS).
- Un **`.env`** rempli — soit copié depuis le template, soit déchiffré depuis le `.env.sops` committé
  (voir [Secrets & Vaultwarden](secrets.md)).

## Premier démarrage

```bash
# 1. le réseau partagé externe (idempotent)
make net

# 2. secrets — SOIT remplir le template …
cp .env.example .env && $EDITOR .env
#    … SOIT, si tu as la clé age, déchiffrer le fichier chiffré committé
make secrets-decrypt            # .env.sops → .env

# 3. démarrer le stack always-on
make infra-up
```

`make infra-up` démarre : Traefik, Postgres, Qdrant, Redis, LiteLLM, OTel Collector, Authentik, NATS, n8n,
Vaultwarden — puis affiche la table des ports.

## Cibles Make

| Cible | Ce qu'elle fait |
|---|---|
| `make net` | Crée le réseau Docker externe `shared-infra-net` (idempotent). |
| `make infra-up` | Déchiffre les secrets si besoin, puis démarre le stack always-on. |
| `make infra-down` | Arrête le stack (garde les volumes / données). |
| `make down` | Arrête **tous** les profils (tunnel + ingest + hr compris). |
| `make tunnel-up` | Ajoute cloudflared (exposition externe, opt-in). |
| `make ingest-up` | Ajoute Indra OCR (lourd, opt-in). |
| `make hr-up` | Ajoute l'app RH Odoo (un conteneur, réutilise le Postgres partagé, opt-in). |
| `make ps` / `make logs` | État des conteneurs / suivi des logs. |
| `make secrets-decrypt` | `.env.sops` → `.env` (auto-exécuté par `infra-up` si `.env` absent). |
| `make secrets-encrypt` | `.env` → `.env.sops` (à lancer après modification des secrets). |
| `make secrets-edit` | Édite les secrets in-place (déchiffre → `$EDITOR` → re-chiffre à la sauvegarde). |

## Profils (opt-in, hors stack par défaut)

Les services lourds ou occasionnels sont derrière des **profils** Compose pour que le `make infra-up` par
défaut reste léger :

- **`hr`** → Odoo (la source RH de référence émettant des événements JML sur NATS). `make hr-up`.
- **`ingest`** → proxy OCR Indra (PDF/scan → Markdown). `make ingest-up`.
- **`tunnel`** → cloudflared (exposition publique via Cloudflare Tunnel + Access). `make tunnel-up`.

## Consommer le stack depuis un projet

Le compose d'un projet déclare le réseau partagé en externe et pointe sur les capacités par nom :

```yaml
networks:
  shared-infra-net:
    external: true

services:
  my-app:
    networks: [shared-infra-net]
    environment:
      - DATABASE_URL=postgres://my_app:…@postgres:5432/my_app
      - QDRANT_URL=http://qdrant:6333
      - LITELLM_BASE_URL=http://litellm:4000
      - OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-collector:4318
```

Crée la DB + le rôle isolés du projet avec le helper :

```bash
./scripts/new-project-db.sh <project> <password>   # idempotent
```

Voir la référence **[Services](services.md)** pour chaque endpoint et les règles d'isolation obligatoires
par projet.
