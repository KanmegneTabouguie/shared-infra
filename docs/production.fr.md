# Production (VPS Contabo)

> shared-infra a d'abord vécu comme une stack **locale** sur le Mac M3 (l'environnement `dev`). Cette
> page documente l'environnement **`prod`** : une copie *always-on* de la même stack sur un **Contabo
> Cloud VPS 8** (8 vCPU / 24 Go / 150 Go NVMe, UE/Nuremberg, ~17 €/mois), reliée au Mac par **Tailscale**.

!!! abstract "Une stack, deux environnements"
    Le Mac garde sa stack locale pour le **dev hors-ligne + la parité dev/prod** ; Contabo fait tourner
    la copie **prod always-on**. Même `docker-compose.yml`, différencié uniquement par un overlay
    `docker-compose.prod.yml` et un `.env.prod`. Le plan d'exécution complet + le suivi se trouvent dans
    [`deploy/PLAN.md`](https://github.com/KanmegneTabouguie/shared-infra/blob/main/deploy/PLAN.md).

---

## Pourquoi un serveur de prod

Pour acquérir une **vraie expérience d'infra de production** — un hôte Linux public durci, des données
always-on avec des sauvegardes off-site testées, un réseau overlay privé, une exposition publique
*identity-aware*, et des déploiements pilotés par la CI — **sans abandonner shared-infra**. Le serveur
fait tourner les mêmes capacités mutualisées ; les data-engines sensibles à la latence (Postgres/Qdrant/
Redis) vivent désormais à côté des apps de prod, et les tiers lourds/occasionnels restent **cloud-free
UE** (Azure + Anthropic, Grafana Cloud, Langfuse, Resend, R2) exactement comme en dev.

## Ce qui tourne sur le serveur

Cœur always-on + SSO + automatisation (le périmètre `prod`) :

| Service | Rôle | `mem_limit` |
|---|---|---|
| Traefik | reverse proxy ; HTTPS admin sur `:443` (Tailscale seulement) | 256m |
| Postgres 17 (PostGIS + pgvector) | relationnel + vecteur + géo, partagé | 2g |
| Qdrant | base vectorielle partagée | 3g |
| Redis | cache/queue partagé (`volatile-lru`) | 768m |
| LiteLLM | une passerelle → Azure + Anthropic | 768m |
| OTel Collector | traces/métriques/logs → Grafana Cloud (+ métriques hôte) | 512m |
| NATS (JetStream) | bus d'événements (`HR_LIFECYCLE`) | 512m |
| Authentik (server + worker) | IdP OIDC pour Access **et** le SSO applicatif | 2g |
| n8n | automatisation de workflows (back-end Postgres) | 1g |
| cloudflared | tunnel sortant → `traefik:80` (apps publiques) | 128m |

Régime permanent ≈ 7–9 Go sur 24 Go. **Les profils opt-in restent off par défaut :** `safety` (DLP PII
Presidio), `ingest` (OCR Indra), `hr` (ERPNext). N'activer `safety` en prod que si une app de prod
utilise le garde-fou.

!!! note "Pas sur le serveur de prod"
    **Vaultwarden** (le break-glass doit vivre hors-serveur), **ERPNext/Indra/Presidio** en always-on
    (profils opt-in), et l'outillage `evals/` + `examples/` (dev/CI uniquement, pas du runtime).

## Topologie

```
  Mac M3 — dev                              Contabo VPS 8 — prod (always-on)
  ├─ shared-infra (local)                   ├─ shared-infra : Traefik · PG17 · Qdrant · Redis · LiteLLM
  ├─ conteneurs apps (dev)                  │     · OTel · NATS · Authentik · n8n   (ports sur 0.0.0.0)
  └─ DBeaver ──┐                            ├─ conteneurs apps de prod (→ data par nom de service)
               │                            ├─ cloudflared (tunnel) → traefik:80 (réseau Docker only)
               │  conn prod                 └─ sauvegardes → R2 ; métriques hôte+app → Grafana Cloud
               └──────── Tailscale ─────────────┘
  Public : internet → Cloudflare (TLS + Access) → cloudflared → traefik:80 → app   (0 port entrant VPS)
  Admin  : Mac → Tailscale → traefik:443 (certs LE DNS-01) / Postgres 5432 / dashboards
```

## Provisionnement (IaC) — Terraform + Ansible

Le serveur est construit avec une séparation stricte **provisionner → joindre → configurer → exécuter** —
un outil par responsabilité, aucun ne fait le travail d'un autre :

| Couche | Outil | Responsabilité |
|---|---|---|
| **Provisionner** | **Terraform** | Instance Contabo ; auth key + ACL Tailscale ; tunnel/Access/DNS Cloudflare ; **état distant R2** |
| **Joindre** | **cloud-init** | *Minimum seulement* — user sudo, clé SSH, `python3`, Tailscale up (pour qu'Ansible se connecte par le tailnet) |
| **Configurer** | **Ansible** (depuis le Mac) | durcissement, ufw, DOCKER-USER v4+v6, Docker, units systemd, clone du dépôt, `make prod-up` |
| **Exécuter** | **Compose + Makefile** | la stack |

```bash
cd terraform && terraform apply          # 0a — instance + clé/ACL Tailscale + edges Cloudflare (état dans R2)
# 0b — cloud-init s'exécute au premier boot (rend le serveur joignable par Ansible via Tailscale)
cd deploy/ansible && ansible-playbook site.yml --tags provision-config   # 0c — configurer l'hôte
```

!!! note "Règles de conception"
    **Ansible remplace un `bootstrap.sh` écrit à la main** (pas de double source de vérité pour la config
    hôte). **Les secrets restent SOPS+age** — pas d'`ansible-vault` ; les tokens Terraform vivent dans
    `terraform.tfvars` (gitignored) + l'état R2 privé. `terraform destroy` **résilie le contrat Contabo
    payant**, donc l'instance porte `prevent_destroy`. Terraform ne contourne pas les ruptures de stock
    Contabo (même pool d'API que la console). **Les images custom sont buildées en CI → `ghcr.io`
    (publiques, amd64) et *pullées* sur la box** (`compose pull && up`) — aucun build ni cache sur le
    serveur ; le Mac build en arm64 en local pour le dev. Les images tierces viennent de leurs propres
    registres, inchangées.

## Modèle de sécurité

!!! danger "Le pare-feu, c'est `DOCKER-USER`, pas ufw"
    Docker publie les ports via ses propres chaînes iptables **avant** ufw : ufw ne peut donc pas
    protéger un port publié. La prod applique le filtrage dans la chaîne **`DOCKER-USER`**, en **`iptables`
    ET `ip6tables`** (Contabo fournit une IPv6 publique) :

    ```
    -A DOCKER-USER -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
    -A DOCKER-USER -i eth0 -m conntrack --ctstate NEW -j DROP   # eth0 = la NIC publique (vérifier : ip -br a)
    -A DOCKER-USER -j RETURN
    ```

    Dropper les connexions **NEW sur la NIC publique** (et non « tout ce qui n'est pas sur `tailscale0` »)
    garde l'**egress** des conteneurs fonctionnel (cloudflared, LiteLLM→Azure, R2, OTel). Un seul
    mécanisme — le oneshot systemd *ou* `ufw-docker`, jamais les deux.

- **0 port public entrant.** Les apps publiques n'atteignent Traefik que via le **Cloudflare Tunnel**
  (cloudflared est sortant) ; le TLS se termine au bord Cloudflare et **Access** garde chaque hostname.
- **Access non contournable en interne.** Les routeurs Traefik publics exécutent un forward-auth qui
  **valide cryptographiquement le JWT `Cf-Access-Jwt-Assertion`** (signature + `aud` par app) — la simple
  présence de l'en-tête ne suffit pas.
- **Authentik = la seule app exposée à Internet** (son flux OIDC doit atteindre le navigateur, donc *en
  amont* d'Access). Gardé à jour ; Access a un **login de secours par code e-mail** et n8n/Grafana
  gardent des comptes **admin locaux** pour qu'une panne d'Authentik ne verrouille pas tout.
- **L'admin passe par Tailscale uniquement.** Postgres `5432`, Qdrant, les dashboards et Traefik `:443`
  (avec de vrais certs Let's Encrypt via **DNS-01** sur `*.int.kanmegne.com`) ne sont joignables que par
  le tailnet ; le nœud rejoint avec une **auth key taguée** (`tag:prod`, sans expiration) et une **ACL**.
- **Secrets :** SOPS+age avec une **clé age propre au serveur** (le `.env` de dev reste Mac-only) ; le
  serveur clone avec une **deploy key en lecture seule** et n'écrit jamais dans git.
- **Le break-glass vit hors-serveur :** le coffre de secrets de référence + la clé age offline sont
  ailleurs ; sur le serveur, le secours est la **console web VNC Contabo + un mot de passe sudo local**.

## DBeaver — un client, les deux bases

DBeaver reste sur le Mac avec deux connexions (Tailscale est le transport — pas de tunnel SSH) :

| | Hôte | Rôle | SSL | Marquée |
|---|---|---|---|---|
| **dev** | `localhost:5432` | par projet | `disable` | — |
| **prod** | `<box-magicdns>.ts.net:5432` | `<proj>_ro` (lecture seule par défaut) | `prefer` | **Production** (rouge, confirmation avant exécution) |

Le `5432` de prod n'est joignable que parce que le Mac est sur le tailnet et que `DOCKER-USER` l'autorise
depuis `tailscale0` ; les interfaces publiques v4 **et** v6 sont pare-feutées, donc il n'est jamais
exposé à Internet.

## Sauvegardes — vrai 3-2-1

Chaque nuit sur le serveur : `pg_dumpall` (couvre n8n — il est `DB_TYPE=postgresdb`) + snapshot Qdrant +
`nats stream backup HR_LIFECYCLE` → **chiffré age vers une clé de backup hors-serveur** → **R2** (bucket
object-lock + expiration lifecycle, token restreint). Un **pull hebdomadaire vers le Mac** est la 3ᵉ
copie. Un **drill de restauration mensuel tourne sur le Mac** (le serveur ne peut pas déchiffrer ses
propres sauvegardes, par conception), restaurant Postgres + Qdrant + NATS dans des cibles jetables et
vérifiant les compteurs de lignes/points/messages.

## Placement d'hébergement — Vercel (frontend) vs VPS (backend + données)

Les frontends vont sur **Vercel** autant que possible ; le VPS est surtout **backend + couche de données
privée** :

- **Frontend (SPA / statique / SSR appelant une API) → Vercel** — CDN + edge, déploiements de preview,
  Hobby gratuit (non-commercial).
- **Backend, workers, tout ce qui a besoin de la couche de données privée → le VPS.** Postgres/Qdrant/
  Redis/LiteLLM/NATS sont privés via Tailscale — **Vercel ne peut pas joindre le tailnet**, donc seul le
  code sur le serveur y accède.
- **Monolithe (frontend+backend fusionnés) → toute l'app sur le VPS.**

!!! tip "Test décisif"
    *A-t-il besoin d'un accès direct à la couche de données privée ?* **Oui → VPS. Non → Vercel.**

```
  Navigateur → Vercel (frontend) ──fetch──▶ api.<proj>.kanmegne.com ─▶ Cloudflare Tunnel ─▶ backend VPS ─▶ données privées
```

L'API backend est une **app publique via le tunnel** (`api.<proj>.kanmegne.com`) avec **sa propre auth
JWT** (pas Cloudflare Access), et son **`ALLOWED_ORIGINS`/CORS inclut l'origine Vercel**. DNS : l'hôte du
frontend → Vercel (CNAME), `api.*` → le tunnel. La config frontend vit dans le **système d'env de
Vercel**, pas SOPS. Les frontends hébergés sur Vercel consomment **0 RAM du VPS**.

## Capacité & montée en charge

Un **tenant** ne fait tourner que *ses propres* conteneurs applicatifs ; il emprunte le Postgres partagé
(1 DB+rôle), Qdrant (1 collection), Redis (1 DB logique), LiteLLM et OTel. Après le socle partagé de
~7–9 Go et ~3–4 Go de marge, il reste **~12–14 Go** pour les tenants — soit environ **~15–20 légers,
~8–12 moyens, ou ~4–6 lourds** (classe Retrieva, 4 conteneurs ≈ 2–3 Go).

- **`mem_limit` sur chaque conteneur de tenant** (comme les services partagés) — packing déterministe,
  aucune app ne peut OOM-killer Postgres. Ordre de grandeur : web/API `256–512m`, worker `256m`, frontend
  SSR `256m`.
- **Le premier plafond, ce sont les connexions Postgres, pas la RAM.** `max_connections=100` ; chaque pool
  de tenant en prend 10–20 → ~5–8 tenants actifs. Ajouter un **pgbouncer** partagé (pooling transaction)
  au-delà de ~6 tenants et les pointer vers `pgbouncer:6432` — double à peu près le compte.
- **Qdrant** : la mémoire croît avec les vecteurs, pas les tenants (sa limite `3g` + l'alerte disque-80%
  sont les garde-fous).

!!! info "Pas besoin de load balancer"
    **Traefik équilibre déjà la charge entre les répliques** d'un service (lancer N répliques d'un backend
    chargé et il fait du round-robin + health-checks). Un LB externe/edge ne sert que pour **≥2 nœuds** et
    vivrait chez **Cloudflare Load Balancing** — et un LB seul n'apporte **aucune HA** sur un seul serveur.
    Ordre de scaling : plus de répliques → palier Contabo supérieur (VPS 12 = 48 Go) → un 2ᵉ nœud +
    Cloudflare LB + Postgres/Qdrant répliqués *seulement* si une vraie HA devient nécessaire (un projet
    séparé, bien plus gros).

**Retrieva** est le tenant de référence, **scindé** : son **frontend tourne sur Vercel**, et
**backend + crew + worker tournent sur le VPS** (3 conteneurs, car ils ont besoin de la couche de données
privée). Prod-ifié : vrais secrets (pas ses défauts dev `JWT`/`ENCRYPTION_KEY`), API backend sur
`api.retrieva.kanmegne.com` (tunnel, auth JWT applicative) avec `ALLOWED_ORIGINS` = l'origine frontend
Vercel, marqueurs de télémétrie `production`, le profil `ingest` s'il lui faut l'OCR, un mot de passe DB
fort + un rôle `retrieva_ro`, et des `mem_limit` sur les trois conteneurs du serveur (frontend = 0 RAM VPS).

## L'exploiter

```bash
# Sur le serveur (clone de ce dépôt, deploy key en lecture seule) :
make prod-up        # cœur + Authentik + n8n + cloudflared, avec docker-compose.prod.yml + .env.prod
make prod-ps        # statut
make prod-logs      # suivre les logs
make prod-down      # arrêter (volumes préservés)

# Secrets (valeurs de prod, chiffrées vers les clés age Mac + serveur) :
make prod-secrets-edit        # déchiffre → $EDITOR → re-chiffre

# Déployer un changement (depuis le Mac, via Tailscale — aussi le chemin CI) :
cd deploy/ansible && ansible-playbook site.yml --tags deploy   # git pull + make prod-up
```

Voir [Démarrage](getting-started.md) pour le workflow de dev et [Secrets & Vaultwarden](secrets.md) pour
le modèle SOPS+age. **Détail d'exécution, suivi par phase et historique des revues de sécurité :**
[`deploy/PLAN.md`](https://github.com/KanmegneTabouguie/shared-infra/blob/main/deploy/PLAN.md).
