# Observabilité & Coûts

## Télémétrie — collecteur local, backends cloud-free (EU)

```
vos apps  ──OTLP──►  shared-otel-collector  ──OTLP/HTTP──►  Grafana Cloud OTLP gateway (EU)
(SDK/Collector)      (:4317 gRPC / :4318 HTTP)              → Mimir  (métriques)
                      fan-in local, porte les creds         → Loki   (logs)
                      (256 Mo)                              → Tempo  (traces)
                                                             géré/routé pour vous · dashboards · free tier

appels LLM  ──callback──►  LiteLLM  ──────────────────────►  Langfuse AUTO-HÉBERGÉ (traces LLM, tenant box)
                                     LANGFUSE_HOST=http://langfuse-web:3000  (langfuse.kanmegne.com)
```

**Managé, pas auto-hébergé (côté Grafana).** AUCUN Grafana/Prometheus/Loki/Tempo/Mimir ne tourne sur la
box — seulement le **collecteur OTel local** (`shared-otel-collector`, 256 Mo), touché à chaque requête,
qui **agrège** la télémétrie de toutes les apps et la transmet à **un seul endpoint OTLP Grafana Cloud**.
Grafana Cloud exécute Mimir/Loki/Tempo + dashboards + alerting et **gère le routage pour vous**. Les stores
lourds sont **cloud-free EU** (zéro RAM locale). **Côté traces LLM**, c'est désormais un **Langfuse
AUTO-HÉBERGÉ sur la box** (`langfuse.kanmegne.com`), **pas** Langfuse Cloud (migré).

### Traces APP → Grafana Cloud

Les apps émettent de l'OTLP vers `otel-collector:4318`, qui exporte vers Grafana Cloud. Isolation par
projet via les attributs de ressource :

```bash
OTEL_SERVICE_NAME=my-app
OTEL_RESOURCE_ATTRIBUTES=project=my-app,deployment.environment=local
```

!!! warning "Un SDK OTel est requis"
    Les variables d'env seules ne produisent rien — l'app doit charger un SDK OTel (ex.
    `@opentelemetry/sdk-node` + auto-instrumentations) qui les lit. Consommateur de référence :
    **retrieva-backend** (instrumenté, spans `project=retrieva` prouvés jusqu'à Grafana).

Le collecteur exporte vers `GRAFANA_CLOUD_OTLP_ENDPOINT` avec `GRAFANA_CLOUD_OTLP_TOKEN` (= **base64** de
`instanceID:token`, **pas** la chaîne `glc_` brute). Helper pour (re)poser les creds sans fuite :
`scripts/set-grafana-otlp.sh`.

### Traces LLM → Langfuse auto-hébergé (sur la box)

Le callback de tracing de LiteLLM cible désormais le **tenant Langfuse auto-hébergé**
(`LANGFUSE_HOST=http://langfuse-web:3000`, public `langfuse.kanmegne.com`) — **pas** Langfuse Cloud
(migré ; voir le `box-deployment.md` du tenant). Un callback `langfuse_otel` dans `litellm/config.yaml`
produit une hiérarchie **SPAN (requête proxy) → GENERATION (appel LLM)**. Isolation par projet via les metadata de chaque requête (`tags`, `session_id`,
`user_id`).

!!! note "Limitation connue — nom du modèle absent dans Langfuse"
    Le callback `langfuse_otel` de cette version de LiteLLM envoie `usage` + **coût** mais n'écrit pas le
    nom du modèle dans le champ que Langfuse lit (`model=None`). Le **coût par appel reste tracé**, donc
    une bascule vers un modèle premium (fallback) reste visible via le coût. Correctif réel quand le besoin
    est là : upgrade de l'image LiteLLM (les versions récentes corrigent le mapping `gen_ai`).

| Capturé par appel | ✓ / ✗ |
|---|---|
| tokens (in/out) · **coût** · input/output · session_id · user_id · tags · hiérarchie | ✓ |
| nom du modèle (`model`) | ✗ (voir la note ci-dessus) |

## Contrôle des coûts — le cap dur vit dans la passerelle

!!! danger "Azure PAYG n'a pas de limite de dépense dure"
    Un abonnement pay-as-you-go ne peut qu'**alerter**, pas stopper net. Le vrai frein est donc la
    **passerelle LiteLLM**, pas Azure.

| Contrôle LiteLLM | Effet |
|---|---|
| `max_budget` ($5/mois sur la master-key) | **Refuse** les appels une fois atteint = un vrai cap dur |
| `rpm_limit` / `tpm_limit` | une boucle qui déraille ne crame pas tout d'un coup |
| `max_tokens` (par requête) | pas de réponse qui explose |
| caching | les requêtes dev répétées ne sont pas re-facturées |
| cost tracking → Langfuse | dépense visible en temps réel |

+ des modèles **cheap** (`gpt-4o-mini` + `text-embedding-3-small` = des centimes), déploiement
**Standard** (pas PTU), idéalement sur le crédit Azure Education ($100 = un cap naturel).

### Garde-fous durs

- Une **alerte budget €1** sur chaque compte cloud (un tripwire qui sonne dès que quoi que ce soit facture).
- **Zéro ressource standing payante** (ni VM / NAT / LB / DB provisionnée / PTU).
- **Need-first + destroyable** (IaC, teardown en une commande).

## Limites free tier à surveiller

| Service | Free tier | Au-delà |
|---|---|---|
| **Azure OpenAI** | — (payé au token, **cappé à la passerelle**) | tokens facturés |
| **Grafana Cloud** | 10k séries · 50 Go logs/traces · 14 j | facturé |
| **Langfuse (auto-hébergé sur la box)** | pas de cap cloud — borné par ClickHouse/Postgres/R2 de la box | auto-géré (sauvegarder ClickHouse) |
| **Resend** | 3k/mois · 100/jour | facturé / bloqué |
| **Cloudflare R2** | 10 Go + egress 0 | storage facturé |

!!! tip "La règle d'or du coût"
    Le seul poste qui peut déraper = **les tokens des modèles** → le **`max_budget` de LiteLLM** est le
    frein. Le reste est soit always-free (non déployé), soit un free tier surveillé.
