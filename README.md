
# shared-infra — capacités mutualisées pour tous les projets locaux (Mac M3)

[![CI](https://github.com/KanmegneTabouguie/shared-infra/actions/workflows/ci.yml/badge.svg)](https://github.com/KanmegneTabouguie/shared-infra/actions/workflows/ci.yml)
[![Docs](https://github.com/KanmegneTabouguie/shared-infra/actions/workflows/docs.yml/badge.svg)](https://github.com/KanmegneTabouguie/shared-infra/actions/workflows/docs.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

> 📖 **Documentation (EN + FR) :** <https://kanmegnetabouguie.github.io/shared-infra/>

> **Statut : BUILDÉ ✅** (compose + configs + Makefile + override Retrieva — validés `docker compose config`).
> Reste : remplir `.env` avec les creds cloud puis `make infra-up`. Objectif : économiser la RAM du Mac (16 Go). **Local = proxies/collecteurs
> légers + les data-engines (PG/Qdrant).** Tout ce qui est **lourd ou occasionnel** (modèles,
> observabilité, email, object storage) = **cloud-free EU**.

---

## Overview (EN)

> The detailed documentation below is in French; this is a short English overview.

**shared-infra** is a single Docker Compose stack of *mutualised capabilities* shared by every project
running locally on an Apple-Silicon Mac (16 GB RAM). Instead of each project booting its own database,
vector store, proxy and telemetry pipeline, they all consume **one** shared set — isolated logically
per project (one DB / Qdrant collection / Traefik hostname / OTel `service.name` / object-storage
bucket / **Langfuse project** each — see [ADR 0005](docs/adr/0005-langfuse-project-per-product.md)).

**The core design decision — a resource-aware local vs. cloud-free split:**
- **Local containers** (latency-sensitive, hit on every request): Traefik (reverse proxy + routing by
  hostname), **Postgres 17** (native-arm64 build with **PostGIS 3.7** + **pgvector 0.8.7**), Qdrant,
  Redis, LiteLLM (one gateway → Azure + Anthropic), OTel Collector, Authentik (SSO), optional
  cloudflared, and Indra.
- **Cloud-free EU** (heavy or occasional — zero local RAM): models (Azure + Anthropic), telemetry
  stores (Grafana Cloud + Langfuse Cloud), transactional email (Resend), object storage (Cloudflare R2).

**Why it exists:** keep the Mac's footprint minimal while still giving every side-project a
production-shaped platform (SSO, observability, a vector DB, an LLM gateway), with **dev/prod parity**
where it matters — the local Postgres major mirrors the cluster's CNPG 17.

**Stack:** Docker Compose · Terraform (IaC) · diagrams-as-code (mingrammer) · Makefile DX · bootstrap
scripts. **Quick start:** copy `.env.example` → `.env`, fill the cloud creds, then `make infra-up`.

---

## 0. Le partage, en un coup d'œil

| Type                                            | Où                        | Services                                                                                                                                                          |
| ----------------------------------------------- | -------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Conteneurs locaux légers**             | `shared-infra` (Docker)  | Traefik · OTel Collector · LiteLLM · **Postgres** · **Qdrant** · (Redis) · cloudflared (opt-in)                                                 |
| **Services cloud-free (creds partagés)** | hébergé EU, 0 RAM locale | Azure + Anthropic (modèles) · Grafana Cloud (télémétrie app) · Langfuse Cloud (LLM) · **Resend** (email) · **Cloudflare R2** (object storage) |

**Rationale du split :** les **data-engines à forte fréquence** (PG/Qdrant, touchés à chaque requête)
restent **locaux** (latence + pas de quota cloud). Tout ce qui est **occasionnel / blob / notification /
lourd** (modèles, stores d'observabilité, fichiers, emails) → **cloud-free**. Résultat : footprint local minimal.

**Règle d'or :** *le projet garde SES conteneurs app ; les capacités (data, AI, réseau, télémétrie, email,
storage) sont mutualisées.* Séparation logique par projet : 1 DB / collection / alias / hostname /
`service.name` / bucket / **projet Langfuse** (1 par produit — [ADR 0005](docs/adr/0005-langfuse-project-per-product.md)).

---

## 1. Quoi partager vs dédier (décisions actées)

| Service                                   | Partager ?  | Comment                                                                                           |
| ----------------------------------------- | ----------- | ------------------------------------------------------------------------------------------------- |
| **LiteLLM gateway** (local)         | ✅✅        | 1 proxy → **Azure (chat + embeddings)** + **Anthropic (chat)** ; clés centralisées |
| **Traefik** (local)                 | ✅✅        | 1 entrée, route par **hostname**, auto-découverte par labels                              |
| **OTel Collector** (local)          | ✅✅        | 1 ingestion OTLP → **Grafana Cloud**                                                       |
| **Postgres** (local)                | ✅          | 1 serveur, **1 DB + 1 rôle par projet**                                                    |
| **Qdrant** (local)                  | ✅          | **1 collection par projet**                                                                 |
| **Redis** (local)                   | 🟡          | index de DB par projet **ou** dédié (léger)                                              |
| **cloudflared** (local)             | ✅ opt-in   | 1 tunnel → expo publique via Traefik + Access                                                    |
| **Resend** (cloud)                  | ✅          | email transactionnel ; **1 clé API** partagée ; `from @kanmegne.com`                    |
| **Cloudflare R2** (cloud)           | ✅          | object storage S3-compat ; **1 bucket par projet**                                          |
| ~~Ollama~~ · ~~MinIO~~ · ~~Mailpit~~ | ❌ retirés | remplacés par cloud (Azure/Anthropic · R2 · Resend)                                            |

---

## 2. AI gateway = LiteLLM (→ Azure + Anthropic)

Backend = **OpenAI-compatible `/v1`** + **alias** (`tier-standard`…). LiteLLM traduit Azure (deployments +
`api-version`) + route + centralise les clés.

```
backend/crew → LiteLLM :4000 → tier-standard=azure/gpt-4o-mini · tier-premium=anthropic/sonnet · embed=azure/text-embedding-3-small
```

Projets : `LITELLM_BASE_URL=http://litellm:4000`, alias only. Azure : 2 deployments (chat + embedding).
Callback **Langfuse Cloud** au gateway (cf. §5). Cloudflare AI Gateway en façade = option cache, plus tard.

## 3. Reverse proxy = Traefik

1 entrée, routage par **hostname**, **labels Docker** (zéro config centrale). `http://retrieva.localhost`,
`http://api.retrieva.localhost`, dashboard `:8081`. Pas de LB (1 instance), pas d'auth (app-side).

## 4. Exposition externe (opt-in) = Cloudflare Tunnel + Access

`cloudflared` (OFF par défaut), tunnel sortant (0 port ouvert) → `<projet>.kanmegne.com` via Traefik.
**🔒 Cloudflare Access OBLIGATOIRE** devant chaque hostname public (protège données + facture LLM).
Creds : **nouveau tunnel** à créer (les anciens sont partis avec le cluster) → `CLOUDFLARE_TUNNEL_TOKEN`.

## 5. Observabilité — collecteur local, backends cloud-free (EU)

```
APP → OTLP → [OTel Collector LOCAL] → Grafana Cloud (Tempo+Loki+Mimir+dashboards, free)
LLM → callback LiteLLM → Langfuse Cloud (free)
```

- **APP** : apps émettent OTLP → `otel-collector:4318` → Grafana Cloud. Isolation par `OTEL_SERVICE_NAME` +
  `OTEL_RESOURCE_ATTRIBUTES=project=…,deployment.environment=local`. Free : 10k séries · 50 Go logs/traces · 14 j · EU.
  **⚠️ Prérequis app = un SDK OTel chargé** (ex. `@opentelemetry/sdk-node` + auto-instrumentations) qui LIT ces
  vars ; sans SDK, les env vars ne produisent rien. **Retrieva-backend = 1er consommateur, instrumenté** (`otel.js`
  gated + `--import`, Sentry retiré) — spans `project=retrieva` prouvés jusqu'à Grafana.
- **LLM** : au gateway (1 config → tous les projets). Self-host Langfuse = lourd (ClickHouse) → **Cloud free** (~50k obs/mois, EU).
- Caveats : télémétrie en cloud (**région EU**, données synthétiques OK) ; limites free tier ; « Grafana Cloud free ≠ fix » valait pour le **cluster prod**, pas ce lab.

**Branchement LLM (LIVE, câblé 2026-11-28).** Callback **`langfuse_otel`** (OTel moderne, pas l'ancien
`langfuse` SDK) dans `litellm/config.yaml` → hiérarchie **SPAN (requête proxy) → GENERATION (appel LLM)**.
`.env` : `LANGFUSE_PUBLIC_KEY` / `LANGFUSE_SECRET_KEY` / `LANGFUSE_OTEL_HOST=https://cloud.langfuse.com` (EU).
`OTEL_V2` laissé **OFF** → seuls les appels LLM sont tracés (sinon les spans health/PG/Redis crament le free tier).
**Isolation projet — règle : 1 projet Langfuse par produit ([ADR 0005](docs/adr/0005-langfuse-project-per-product.md)).**
Chaque produit pose ses propres clés `<PRODUIT>_LANGFUSE_*` (spans app/agent + prompt management dans
SON projet) ; les clés partagées = usage plateforme. **Chaque appel LLM loggé UNE SEULE FOIS** (plan
free = 50k unités/mois, chaque observation = 1 unité) : le **gateway possède les générations**
(modèle/tokens/coût), l'**app SDK ne logge QUE ses propres spans**. **Phase 1** (actuelle) : traces
gateway dans le projet partagé, isolées par tags `"project:…"` (callback LiteLLM global unique) ;
**Phase 2** (traces complètes par produit) : clé virtuelle LiteLLM par produit + propagation du
`trace_id` → la génération gateway s'imbrique sous la trace app, dans le projet du produit, sans unité
supplémentaire.

**Branchement APP → Grafana Cloud (LIVE, câblé 2026-11-28).** Le collecteur `otel-collector` exporte vers
`https://otlp-gateway-prod-eu-west-2.grafana.net/otlp` (stack `kanmegnea.grafana.net`). `.env` :
`GRAFANA_CLOUD_OTLP_ENDPOINT` + `GRAFANA_CLOUD_OTLP_TOKEN` (= **base64** `instanceID:token`, PAS le `glc_` brut).
Prouvé live : span de test → collecteur `200` + export accepté par Grafana (aucune erreur d'auth). Helper pour
(re)poser les creds sans fuite : `scripts/set-grafana-otlp.sh`. **1er consommateur app = Retrieva-backend**
(instrumenté OTel, `otel.js` + `--import`, Sentry retiré) → spans `service.name=retrieva-backend project=retrieva`
reçus par le collecteur et exportés vers Grafana (prouvé via le debug exporter).

| Capturé par appel | ✓/✗ |
|---|---|
| tokens (input/output) · **coût** · input/output · session_id · user_id · tags · hiérarchie | ✓ |
| **nom du modèle** (`model`) | ✗ — voir ci-dessous |

> **LIMITATION CONNUE — le NOM DU MODÈLE n'apparaît pas dans Langfuse (`model=None`).** Prouvé par capture
> du span OTel brut : le modèle résolu existe côté litellm (`gen_ai.request.model=claude-haiku-4-5-20251001`,
> `litellm.provider.model=anthropic/…`) **mais** le callback `langfuse_otel` de cette version envoie `usage`+`coût`
> sans écrire le modèle dans le champ que Langfuse lit (idem callback classique `langfuse` → systémique, pas un
> souci de clé/config). Le callback générique `otel` a bien le modèle mais **perd** le mapping natif
> (session/user/tags/nom) **et** n'ingère pas → mauvais échange, écarté. **Le coût par appel reste tracé** → une
> bascule vers un modèle premium (fallback) reste visible via le coût. **Correctif réel quand le besoin est là =
> upgrade de l'image litellm** (les versions récentes corrigent le mapping `gen_ai`).

## 6. Email (Resend + Cloudflare Routing) + Object storage (Cloudflare R2) — cloud, creds partagés

Pas de conteneur local — des **API cloud** via creds dans `shared-infra/.env`. **Détail + runbook : [docs/email.md](docs/email.md).**

- **Resend (SORTANT, email transactionnel, free ~3k/mois, 100/j).** Les apps envoient via l'API/SMTP Resend + `RESEND_API_KEY`.
  Domaine d'envoi = **`kanmegne.com`** (vérifié DKIM + return-path `send.kanmegne.com` — coexiste avec le Routing entrant).
  `from` par projet (`noreply@<proj>.kanmegne.com`, tag Resend). ⚠️ Resend **envoie de VRAIS emails** (pas un catcher) →
  en dev, `RESEND_API_KEY` vide = no-op ; sinon utilise **ta propre adresse** pour ne pas spammer ni cramer le quota.
- **Cloudflare Email Routing (ENTRANT, free).** Catch-all + `contact@`/`admin@`/`support@`@kanmegne.com → **Gmail**
  (`kanmegnea@gmail.com`). Zéro boîte hébergée. **Répond-as** : Gmail « Send mail as » via le SMTP Resend affiche
  `contact@kanmegne.com`. (MX/SPF racine = Cloudflare ; Resend sur `send.` → aucun conflit ; c'est pourquoi **pas de Zoho**.)
- **Cloudflare R2 (object storage S3-compat, free 10 Go + egress 0).** SDK AWS S3 pointé sur l'endpoint R2.
  **1 bucket par projet** (`retrieva`, `projet_x`…). ⚠️ Clés R2 **à régénérer** (les anciennes étaient dans Vault → parties).

## 7. Hygiène opérationnelle (règles, pas des services)

- **Limites mémoire** (`mem_limit` / `deploy.resources.limits`) sur les conteneurs → empêche un projet d'**OOM le Mac** (16 Go).
- **Orchestration** : un **Makefile** (`make infra-up`, `make retrieva-up`, `make down`) pour gérer infra + N projets sans 10 commandes.
- **Données partagées = wipeable** (comme le cleanup Docker récent) → assumer « reseedable » **ou** un petit `pg_dump` périodique.
- **Log rotation** : `max-size`/`max-file` sur tous les services.

---

## 8. Règles d'isolation (OBLIGATOIRES)

| Capacité             | Isolation par projet                                                     |
| --------------------- | ------------------------------------------------------------------------ |
| Postgres              | 1 database + 1 rôle (`postgres://projet_x:…@postgres:5432/projet_x`) |
| Qdrant                | 1 collection (`projet_x_<usage>`)                                      |
| Redis                 | 1 index de DB ou préfixe de clés                                       |
| LiteLLM               | alias (stateless)                                                        |
| Traefik / cloudflared | 1 hostname (`.localhost` / `.kanmegne.com`)                          |
| Observabilité        | 1 `service.name` + `project`                                         |
| **R2**          | **1 bucket par projet**                                            |
| **Resend**      | tag/`from` par projet (clé partagée)                                 |

---

## 9. Contraintes & compromis

1. **Fin du « keyless » (Ollama retiré)** → inférence = clé cloud. **Retrieva jury** reste autonome
   (`docker-compose.yml` + clé Anthropic `retrieva-app/.env`) ; `docker-compose.shared.yml` (override) → shared-infra.
2. **Coût token** (Azure + Anthropic, bon marché). **Expo publique → Access obligatoire** (anti-facture).
3. **Dim embedding** `bge-m3` 1024 → `text-embedding-3-small` 1536 → **collection Qdrant à la bonne dim**.
4. **Version-pinning** (1 PG/Qdrant = 1 version) · **Blast radius** (wipe = reseed) · **Dépendance réseau** (cloud).
5. **Free tiers cloud** (Grafana/Langfuse/Resend/R2) : quotas OK pour un lab solo, à surveiller sous load-test.
6. **Resend = vrais emails** (pas de catcher local) → discipline sur les adresses de test.

---

## 10. Contrôle des coûts (Azure + cloud-free)

> **Le hard-cap vit dans le gateway LiteLLM, pas dans Azure.** ⚠️ Un abonnement **PAYG ne peut PAS avoir
> de spending-limit dur** — seulement des **alertes**. Donc le vrai frein est le gateway.

### Les modèles (le seul coût assumé) — plafonnés AU GATEWAY

| Contrôle LiteLLM                                    | Effet                                                                   |
| ---------------------------------------------------- | ----------------------------------------------------------------------- |
| **`max_budget`** ($5/mois sur la master-key) | **REFUSE** les appels une fois atteint = **hard-cap réel** |
| **`rpm_limit` / `tpm_limit`**              | une boucle qui déraille ne crame pas tout d'un coup                    |
| **`max_tokens`** (cap/requête)              | pas de réponse qui explose                                             |
| **caching** (LiteLLM / Cloudflare AI Gateway)  | requêtes dev répétées = **pas re-facturées**                 |
| **cost tracking** → Langfuse                  | dépense visible en temps réel                                         |

+ modèles **cheap** (`gpt-4o-mini` + `text-embedding-3-small` = centimes), déploiement **Standard (pas PTU)**.
  Idéalement sur le **crédit Azure Education** ($100 = cap naturel) ; sinon PAYG + **alerte €5**.

### Azure hors modèles = NON déployé (need-first)

Pour le shared-infra, **Azure = les modèles uniquement.** Les always-free (Functions / Cosmos / Container
Apps / Static Web Apps) = **menu futur, pas allumés.** Rien de déployé = **zéro débordement.** Si un jour
utilisés : **scale-to-zero** (`min=0`), **Consumption** only, Cosmos « Apply Free Tier » + cap RU,
**éviter Azure Monitor** (→ on passe par Grafana Cloud). « Always-free » = gratuit **DANS un quota**, pas illimité.

### Garde-fous durs

- **Budget-alerte €1** sur chaque compte (tripwire — sonne dès que quoi que ce soit facture).
- **Zéro ressource standing payante** (VM / NAT / LB / DB provisionnée / PTU).
- **Need-first + destroyable** (IaC `minicloud-cloud`, teardown 1 commande).
- **Cost Analysis + Advisor** regardés chaque semaine.

### Limites free tier des services cloud (à surveiller)

| Service                  | Free tier                                        | Au-delà         |
| ------------------------ | ------------------------------------------------ | ---------------- |
| **Azure OpenAI**   | — (payé au token, **cappé au gateway**) | tokens facturés |
| **Grafana Cloud**  | 10k séries · 50 Go logs/traces · 14 j         | facturé         |
| **Langfuse Cloud** | ~50k obs/mois                                    | upgrade requis   |
| **Resend**         | 3k/mois · 100/j                                 | facturé/bloqué |
| **R2**             | 10 Go + egress 0                                 | storage facturé |

**Règle d'or coût :** le seul poste qui peut déraper = **les tokens des modèles** → **le gateway LiteLLM
est le frein** (`max_budget`). Le reste est soit always-free (non déployé), soit free-tier à quota (surveillé).

---

## 11. Architecture (cible)

![shared-infra — system design (local Mac M3)](diagrams/shared_infra.png)

> **Diagramme généré en diagram-as-code** — source `diagrams/shared_infra.py` (mingrammer `diagrams` +
> Graphviz) ; régénère avec `python3 diagrams/shared_infra.py` (→ PNG + SVG). Convention : **trait plein =
> flux principal · tirets = dépendance/cloud**, chaque arête porte un **verbe**. Le schéma ASCII ci-dessous
> est la version texte de référence.

```
shared-infra/ (compose dédié, réseau externe « shared-infra-net »)
├── traefik         :80/:443 (+ dashboard :8081)
├── otel-collector  :4317/:4318  → Grafana Cloud
├── cloudflared     (tunnel opt-in, Access)         → traefik:80
├── litellm         :4000  (→ Azure + Anthropic ; callback → Langfuse Cloud)
├── postgres        :5432  (N databases)
├── qdrant          :6333  (N collections)
└── redis           :6379  (option)

CLOUD-FREE (EU, creds dans .env) :
  Azure + Anthropic (modèles) · Grafana Cloud (app) · Langfuse Cloud (LLM) · Resend (email) · R2 (object storage)

projet (Retrieva…) → réseau partagé : Traefik(hostname) · postgres · qdrant · litellm · otel-collector
                   → cloud direct (SDK + creds) : Resend · R2
```

---

## 12. Connexions (DBeaver + dashboards + hostnames)

| Service               | Accès                                     | Outil                                        |
| --------------------- | ------------------------------------------ | -------------------------------------------- |
| Apps (local)          | `http://<projet>.localhost`              | navigateur (Traefik)                         |
| Apps (public, opt-in) | `https://<projet>.kanmegne.com` (Access) | navigateur (tunnel)                          |
| **PostgreSQL**  | `localhost:5432`                         | **DBeaver** (« Show all databases ») |
| Qdrant                | `http://localhost:6333/dashboard`        | dashboard Qdrant                             |
| LiteLLM               | `localhost:4000/v1` · `/health`       | OpenAI-compat                                |
| Traefik               | `http://localhost:8081`                  | dashboard routes                             |
| Télémétrie APP     | `https://<org>.grafana.net`              | Grafana Cloud                                |
| Télémétrie LLM     | `https://cloud.langfuse.com` (EU)        | Langfuse Cloud                               |
| Email                 | `https://resend.com/emails`              | Resend (logs d'envoi)                        |
| Object storage        | dashboard R2 Cloudflare                    | R2 (buckets)                                 |

> Fiche DBeaver : `../dbeaver/dbeaver-database-support.md`.

---

## 13. À builder (quand prêt)

- [ ] `shared-infra/docker-compose.yml` — traefik + postgres + qdrant + litellm + otel-collector (+ redis? + cloudflared opt-in) + réseau externe + `mem_limit` + log rotation.
- [ ] `litellm-config.yaml` (alias → providers + callback Langfuse) · `otel-collector-config.yaml` (OTLP → Grafana Cloud).
- [ ] `shared-infra/.env.example` (placeholders) : `AZURE_API_KEY/BASE/VERSION` · `ANTHROPIC_API_KEY` · `LITELLM_MASTER_KEY` ·
  `CLOUDFLARE_TUNNEL_TOKEN` · `GRAFANA_CLOUD_OTLP_ENDPOINT`+`GRAFANA_CLOUD_OTLP_TOKEN` ·
  `LANGFUSE_PUBLIC_KEY`+`SECRET_KEY`+`HOST` · `RESEND_API_KEY`+`EMAIL_FROM` ·
  `R2_ACCOUNT_ID`+`R2_ACCESS_KEY_ID`+`R2_SECRET_ACCESS_KEY`+`R2_ENDPOINT`.
- [x] Comptes/creds cloud : **Grafana Cloud (EU) ✅ câblé** · **Langfuse Cloud (EU) ✅ câblé** · **nouveau tunnel** Cloudflare (todo) · **Resend** (clé + domaine, todo) · **R2** (bucket + clés régénérées, todo).
- [ ] `Makefile` (infra-up / <projet></projet>-up / down).
- [ ] Init : `CREATE DATABASE/USER` + bucket R2 par projet.
- [ ] 1er conso = **Retrieva** : `retrieva-app/docker-compose.shared.yml` (override) → retire postgres/qdrant, repointe LiteLLM,
  crée `retrieva` DB/collection (dim 1536) + bucket R2 + labels Traefik + env OTel.
- [ ] Vérif : `docker compose up` (Retrieva seul, mode jury) marche TOUJOURS en autonome.
- [ ] (Plus tard) Cloudflare AI Gateway en façade de LiteLLM.

---

## Hors scope (décisions de périmètre, PAS des oublis)

Identity provider partagé (Authentik/Keycloak — l'auth app suffit) · registry d'images (build local) · message bus dédié
(Redis/BullMQ couvre) · load balancer (1 instance/local) · Kafka/data-platform. Besoin réel d'abord, sinon on n'ajoute pas.

## Rappel contexte

Machine unique = **MacBook Air M3, 16 Go** (minicloud physique discard — plus de cluster). Twin mono-Mac de
l'ancienne plateforme : Traefik≈ingress · cloudflared≈tunnel · LiteLLM≈AI gateway · OTel≈couche OTel ·
PG/Qdrant≈data. Lourd/occasionnel = **cloud-free EU** (Azure/Anthropic · Grafana Cloud · Langfuse · Resend · R2).
