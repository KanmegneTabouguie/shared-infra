# shared-infra — orchestration (make <cible>). Détail : ./README.md
NET      := shared-infra-net
COMPOSE  := docker compose
RETRIEVA := ../retrieva-app

.DEFAULT_GOAL := help
.PHONY: help net infra-up infra-down tunnel-up down logs ps retrieva-up retrieva-jury retrieva-down

help: ## Liste les cibles
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

net: ## Crée le réseau Docker externe partagé (idempotent)
	@docker network inspect $(NET) >/dev/null 2>&1 || docker network create $(NET)

infra-up: net ## Démarre shared-infra (traefik, pg, qdrant, redis, litellm, otel)
	@test -f .env || { echo "❌ .env manquant — cp .env.example .env puis remplis-le"; exit 1; }
	$(COMPOSE) up -d
	@echo "✅ shared-infra up — Traefik :8081 · Postgres :5432 · Qdrant :6333/dashboard · LiteLLM :4000 · OTel :4318"

infra-down: ## Arrête shared-infra (garde les volumes/données)
	$(COMPOSE) down

tunnel-up: net ## Ajoute cloudflared (exposition externe, opt-in)
	$(COMPOSE) --profile tunnel up -d cloudflared

ingest-up: net ## Ajoute Indra OCR (parsing/OCR mutualisé, opt-in — lourd)
	$(COMPOSE) --profile ingest up -d --build indra

ingest-down: ## Arrête Indra OCR
	$(COMPOSE) --profile ingest stop indra

down: ## Arrête shared-infra
	$(COMPOSE) --profile tunnel down

logs: ## Logs suivis de shared-infra
	$(COMPOSE) logs -f

ps: ## État des conteneurs shared-infra
	$(COMPOSE) ps

# --- Retrieva (1er consommateur) ---
retrieva-up: infra-up ## Retrieva en mode PARTAGÉ (utilise shared-infra)
	cd $(RETRIEVA) && $(COMPOSE) --env-file ../shared-infra/.env -f docker-compose.shared.yml up -d
	@echo "✅ Retrieva (partagé) → http://retrieva.localhost (API :3007) · DB/Qdrant/LLM = shared-infra"

retrieva-jury: ## Retrieva AUTONOME (mode jury, sans shared-infra)
	cd $(RETRIEVA) && $(COMPOSE) up -d
	@echo "✅ Retrieva (autonome) → http://localhost:3000"

retrieva-down: ## Arrête Retrieva (les 2 modes)
	cd $(RETRIEVA) && $(COMPOSE) -f docker-compose.shared.yml down 2>/dev/null || true
	cd $(RETRIEVA) && $(COMPOSE) down 2>/dev/null || true
