# shared-infra — orchestration (make <cible>). Détail : ./README.md
NET      := shared-infra-net
COMPOSE  := docker compose
RETRIEVA := ../retrieva-app

# PROD (Oracle Cloud Always-Free A1 box) — base + prod overlay + the `tunnel` profile (cloudflared).
# On the box, `.env` IS the prod env (decrypted from .env.prod.sops), so no --env-file flag.
PROD_COMPOSE := $(COMPOSE) -f docker-compose.yml -f docker-compose.prod.yml --profile tunnel

# Retrieva PROD tier (tenant #1 ON THE BOX): backend + crew + worker, ghcr images, no frontend
# (→ Vercel). Compose lives in-repo at workloads/retrieva/; consumes shared-infra's decrypted .env
# + the CD-written image tags (workloads/retrieva/.env.retrieva.tags). Run from the shared-infra root.
RETRIEVA_PROD_COMPOSE := $(COMPOSE) --env-file .env --env-file workloads/retrieva/.env.retrieva.tags -f workloads/retrieva/docker-compose.prod.yml

.DEFAULT_GOAL := help
.PHONY: help net infra-up infra-down tunnel-up ingest-up ingest-down hr-up hr-down down logs ps retrieva-up retrieva-jury retrieva-down retrieva-prod-up retrieva-prod-down retrieva-prod-logs retrieva-prod-ps secrets-decrypt secrets-encrypt secrets-edit prod-secrets-decrypt prod-secrets-encrypt prod-secrets-edit prod-up prod-down prod-logs prod-ps

# SOPS + age — secrets encrypted at rest. Private identity: ~/.config/sops/age/keys.txt
AGE_KEY  := $(HOME)/.config/sops/age/keys.txt
SOPS     := SOPS_AGE_KEY_FILE=$(AGE_KEY) sops --input-type dotenv --output-type dotenv

help: ## Liste les cibles
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

net: ## Crée le réseau Docker externe partagé (idempotent)
	@docker network inspect $(NET) >/dev/null 2>&1 || docker network create $(NET)

infra-up: net secrets-decrypt ## Démarre shared-infra (traefik, pg, qdrant, redis, litellm, otel, nats, n8n, authentik)
	@test -f .env || { echo "❌ .env manquant — cp .env.example .env puis remplis-le (ou make secrets-decrypt)"; exit 1; }
	$(COMPOSE) up -d
	@sleep 3; ./scripts/new-project-db.sh n8n "$${N8N_DB_PASSWORD:-n8n}" >/dev/null 2>&1 || true   # DB n8n (idempotent, volume déjà init)
	@echo "✅ shared-infra up — Traefik :8081 · Postgres :5432 · Qdrant :6333 · LiteLLM :4000 · OTel :4318 · NATS :4222/:8222 · n8n :5678 · Authentik :9100"

infra-down: ## Arrête shared-infra (garde les volumes/données)
	$(COMPOSE) down

tunnel-up: net ## Ajoute cloudflared (exposition externe, opt-in)
	$(COMPOSE) --profile tunnel up -d cloudflared

ingest-up: net ## Ajoute Indra OCR (parsing/OCR mutualisé, opt-in — lourd)
	$(COMPOSE) --profile ingest up -d --build indra

ingest-down: ## Arrête Indra OCR
	$(COMPOSE) --profile ingest stop indra

safety-up: net ## Ajoute Presidio content-safety / PII (analyzer + anonymizer, opt-in)
	$(COMPOSE) --profile safety up -d
	@echo "✅ Presidio → analyzer :5001 · anonymizer :5002 (API internes presidio-analyzer:3000 / presidio-anonymizer:3000)"
	@echo "   smoke : ./scripts/presidio-smoke.sh"

safety-down: ## Arrête Presidio
	$(COMPOSE) --profile safety stop presidio-analyzer presidio-anonymizer

eval: ## Lance la suite d'évals promptfoo (modèle + juge via LiteLLM → sous le budget cap)
	@test -f .env || { echo "❌ .env manquant (make secrets-decrypt)"; exit 1; }
	docker run --rm --network $(NET) --env-file .env -e HOME=/tmp \
	  -v "$(PWD)/evals:/project" -w /project --entrypoint promptfoo \
	  ghcr.io/promptfoo/promptfoo:latest eval -c promptfooconfig.yaml

guardrail-demo: ## Démo garde-fou LLM (Presidio redact → LiteLLM → Presidio redact). Prérequis: make safety-up
	@test -f .env || { echo "❌ .env manquant (make secrets-decrypt)"; exit 1; }
	docker run --rm --network $(NET) --env-file .env \
	  -v "$(PWD)/examples/llm-guardrail:/app:ro" -w /app python:3.12-slim \
	  python guardrail.py $(TEXT)

hr-up: net ## Ajoute Odoo (source RH JML, opt-in — 1 conteneur, réutilise le Postgres partagé)
	@test -f .env || { echo "❌ .env manquant — cp .env.example .env puis remplis-le"; exit 1; }
	$(COMPOSE) --profile hr up -d
	@echo "✅ Odoo (profil hr) → http://odoo.localhost (ou :8069)"
	@echo "   ⏳ 1er démarrage : le gestionnaire crée la base 'odoo' (mot de passe maître = \$$ODOO_ADMIN_PASSWORD)."
	@echo "   Suivi : docker logs -f shared-odoo"

hr-down: ## Arrête Odoo (garde le volume/données odoo_data + la base Postgres)
	$(COMPOSE) --profile hr stop odoo

down: ## Arrête shared-infra (tous profils)
	$(COMPOSE) --profile tunnel --profile ingest --profile hr --profile safety down

logs: ## Logs suivis de shared-infra
	$(COMPOSE) logs -f

ps: ## État des conteneurs shared-infra
	$(COMPOSE) ps

# --- Secrets (SOPS + age) ---
secrets-decrypt: ## Déchiffre .env.sops -> .env (si .env absent). No-op si pas de .env.sops (compat)
	@if [ -f .env.sops ] && [ ! -f .env ]; then \
	  test -f $(AGE_KEY) || { echo "❌ clé age absente ($(AGE_KEY)) — impossible de déchiffrer .env.sops"; exit 1; }; \
	  $(SOPS) --decrypt .env.sops > .env && echo "🔓 .env déchiffré depuis .env.sops"; \
	elif [ -f .env.sops ] && [ -f .env ]; then \
	  echo "ℹ️  .env déjà présent — non écrasé (make secrets-encrypt pour re-chiffrer tes modifs)"; \
	fi

secrets-encrypt: ## Chiffre .env -> .env.sops (committable). À lancer après avoir modifié .env
	@test -f .env || { echo "❌ .env absent"; exit 1; }
	@test -f $(AGE_KEY) || { echo "❌ clé age absente ($(AGE_KEY))"; exit 1; }
	$(SOPS) --encrypt .env > .env.sops
	@echo "🔒 .env.sops mis à jour — git add .env.sops && commit"

secrets-edit: ## Édite les secrets in-place (déchiffre, ouvre $$EDITOR, re-chiffre à la sauvegarde)
	@test -f $(AGE_KEY) || { echo "❌ clé age absente ($(AGE_KEY))"; exit 1; }
	SOPS_AGE_KEY_FILE=$(AGE_KEY) sops .env.sops

# --- PROD (Oracle Cloud Always-Free A1 box — voir deploy/PLAN.md) ---
# NB: ces cibles tournent SUR LA BOX. Sur le Mac dev, prod-secrets-decrypt refuse d'écraser le .env dev.
prod-secrets-decrypt: ## Déchiffre .env.prod.sops -> .env (box only ; n'écrase JAMAIS un .env existant)
	@test -f .env.prod.sops || { echo "❌ .env.prod.sops absent (créé à l'étape apply : secrets prod chiffrés Mac+box)"; exit 1; }
	@if [ -f .env ]; then \
	  echo "ℹ️  .env déjà présent — non écrasé (sur le Mac dev c'est voulu ; sur la box : shred .env d'abord si rotation)"; \
	else \
	  test -f $(AGE_KEY) || { echo "❌ clé age absente ($(AGE_KEY))"; exit 1; }; \
	  $(SOPS) --decrypt .env.prod.sops > .env && echo "🔓 .env (PROD) déchiffré depuis .env.prod.sops"; \
	fi

prod-secrets-encrypt: ## Chiffre .env (prod) -> .env.prod.sops (committable). À lancer sur la box après édition
	@test -f .env || { echo "❌ .env absent"; exit 1; }
	@test -f $(AGE_KEY) || { echo "❌ clé age absente ($(AGE_KEY))"; exit 1; }
	$(SOPS) --encrypt .env > .env.prod.sops
	@echo "🔒 .env.prod.sops mis à jour — git add .env.prod.sops && commit"

prod-secrets-edit: ## Édite .env.prod.sops in-place (déchiffre, $$EDITOR, re-chiffre à la sauvegarde)
	@test -f $(AGE_KEY) || { echo "❌ clé age absente ($(AGE_KEY))"; exit 1; }
	SOPS_AGE_KEY_FILE=$(AGE_KEY) sops .env.prod.sops

prod-up: net prod-secrets-decrypt ## Démarre shared-infra en PROD (box Oracle A1 : core + Authentik + n8n + cloudflared)
	@test -f .env || { echo "❌ .env (prod) manquant — make prod-secrets-decrypt"; exit 1; }
	$(PROD_COMPOSE) up -d --build
	@sleep 3; ./scripts/new-project-db.sh n8n "$${N8N_DB_PASSWORD:-n8n}" >/dev/null 2>&1 || true
	@echo "✅ shared-infra PROD up — admin via Cloudflare Access (cloudflared access) · apps via Cloudflare Tunnel"

prod-down: ## Arrête la prod (garde les volumes/données)
	$(PROD_COMPOSE) down

prod-logs: ## Logs suivis de la prod
	$(PROD_COMPOSE) logs -f

prod-ps: ## État des conteneurs prod
	$(PROD_COMPOSE) ps

# --- Retrieva (1er consommateur) ---
retrieva-up: infra-up ## Retrieva en mode PARTAGÉ (utilise shared-infra)
	cd $(RETRIEVA) && $(COMPOSE) --env-file ../shared-infra/.env -f docker-compose.shared.yml up -d
	@echo "✅ Retrieva (partagé) → http://retrieva.localhost (API :3007) · DB/Qdrant/LLM = shared-infra"

retrieva-jury: ## Retrieva AUTONOME (mode jury, sans shared-infra)
	cd $(RETRIEVA) && $(COMPOSE) up -d
	@echo "✅ Retrieva (autonome) → http://localhost:3000"

retrieva-down: ## Arrête Retrieva (les 2 modes)
	cd $(RETRIEVA) && $(COMPOSE) -f docker-compose.shared.yml down 2>/dev/null || true

# --- Retrieva PROD (tier backend SUR LA BOX — images ghcr, frontend sur Vercel) ---
# NB: ces cibles tournent SUR LA BOX (shared-infra en prod requis : make prod-up), depuis la racine
# shared-infra. workloads/retrieva/.env.retrieva.tags (gitignoré) porte RETRIEVA_BACKEND_TAG /
# RETRIEVA_CREW_TAG — écrit par le pipeline CD (ou à la main au 1er déploiement).
retrieva-prod-up: ## Déploie/MAJ le tier Retrieva en PROD (pull ghcr + up -d ; box only)
	@test -f workloads/retrieva/.env.retrieva.tags || { echo "❌ workloads/retrieva/.env.retrieva.tags manquant (RETRIEVA_BACKEND_TAG/RETRIEVA_CREW_TAG) — écrit par le CD"; exit 1; }
	@test -f .env || { echo "❌ shared-infra/.env (prod) manquant — make prod-secrets-decrypt"; exit 1; }
	$(RETRIEVA_PROD_COMPOSE) pull
	$(RETRIEVA_PROD_COMPOSE) up -d
	@echo "✅ Retrieva PROD up → https://api.retrieva.kanmegne.com (frontend : Vercel)"

retrieva-prod-down: ## Arrête le tier Retrieva PROD (garde les données partagées)
	$(RETRIEVA_PROD_COMPOSE) down

retrieva-prod-logs: ## Logs suivis du tier Retrieva PROD
	$(RETRIEVA_PROD_COMPOSE) logs -f

retrieva-prod-ps: ## État des conteneurs Retrieva PROD
	$(RETRIEVA_PROD_COMPOSE) ps
	cd $(RETRIEVA) && $(COMPOSE) down 2>/dev/null || true
