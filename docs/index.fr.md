# shared-infra

> Un seul stack Docker Compose de **capacités mutualisées** partagées par tous les projets qui tournent
> en local sur un Mac Apple Silicon (16 Go de RAM). Au lieu que chaque projet démarre sa propre base de
> données, son vector store, son proxy, son SSO et son pipeline de télémétrie, ils consomment **un seul**
> ensemble partagé — isolé logiquement par projet.

[![CI](https://github.com/KanmegneTabouguie/shared-infra/actions/workflows/ci.yml/badge.svg)](https://github.com/KanmegneTabouguie/shared-infra/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://github.com/KanmegneTabouguie/shared-infra/blob/main/LICENSE)

---

## La décision de conception centrale — un split local vs. cloud-free selon les ressources

Un seul Mac de 16 Go ne peut pas héberger une plateforme en forme de prod *et* les conteneurs de chaque
projet. Le stack répartit donc les capacités selon **leur fréquence et leur poids d'utilisation** :

- **Conteneurs locaux** — sensibles à la latence, touchés à chaque requête : **Traefik** (reverse proxy,
  routage par hostname), **Postgres 17** (arm64 natif, PostGIS + pgvector), **Qdrant**, **Redis**,
  **LiteLLM** (une passerelle LLM), **OTel Collector**, **Authentik** (SSO), **NATS** (bus d'événements),
  **n8n** (automatisation), **Vaultwarden** (coffre secrets), plus en opt-in **Indra** (OCR) / **Odoo**
  (RH) / **cloudflared**.
- **Cloud-free EU** — lourd ou occasionnel, **zéro RAM locale** : modèles (Azure + Anthropic), télémétrie
  app (Grafana Cloud), email transactionnel (Resend), object storage (Cloudflare R2). *(L'observabilité des
  traces LLM est un **Langfuse auto-hébergé** sur la box — un tenant, pas un backend cloud.)*

!!! tip "La règle d'or"
    *Un projet garde ses **propres** conteneurs applicatifs ; les **capacités** (data, IA, réseau,
    télémétrie, email, storage) sont mutualisées.* Chaque projet est isolé logiquement : une DB / une
    collection Qdrant / un hostname Traefik / un `service.name` OTel / un bucket R2.

## Pourquoi ça existe

Garder le footprint du Mac minimal tout en offrant à chaque projet une plateforme **en forme de prod**
(SSO, observabilité, un vector DB, une passerelle LLM), avec une **parité dev/prod** là où elle compte —
le major Postgres local reflète le CNPG 17 de l'ancien cluster.

## Démarrage rapide

```bash
cp .env.example .env     # remplis les creds cloud (ou : make secrets-decrypt si tu as la clé age)
make infra-up            # démarre le stack partagé
```

Puis pointe chaque projet sur le réseau partagé (`shared-infra-net`) : `postgres:5432` · `qdrant:6333` ·
`litellm:4000` · `otel-collector:4318` · `nats:4222`.

Voir **[Démarrage](getting-started.md)** pour le workflow complet, **[Services](services.md)** pour la
référence des capacités, et **[Secrets & Vaultwarden](secrets.md)** pour le modèle de chiffrement SOPS.

## En un coup d'œil

| Couche | Où | Services |
|---|---|---|
| **Conteneurs locaux légers** | `shared-infra` (Docker) | Traefik · Postgres · Qdrant · Redis · LiteLLM · OTel Collector · Authentik · NATS · n8n · Vaultwarden · (Indra / Odoo / cloudflared opt-in) |
| **Cloud-free (creds partagés)** | hébergé EU, 0 RAM locale | Azure + Anthropic (modèles) · Grafana Cloud (télémétrie app) · Resend (email) · Cloudflare R2 (object storage) |
| **Auto-hébergé sur la box** | observabilité LLM | **Langfuse** (tenant, `langfuse.kanmegne.com`) — la cible du callback de tracing de LiteLLM (était Langfuse Cloud) |
