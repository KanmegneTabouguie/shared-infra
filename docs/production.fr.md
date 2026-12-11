# Production (VPS Oracle Cloud Always-Free)

> shared-infra a d'abord vécu comme une stack **locale** sur le Mac M3 (l'environnement `dev`). Cette
> page documente l'environnement **`prod`** : une copie *always-on* de la même stack sur un **VM Oracle
> Cloud Always-Free Ampere A1** (arm64, ~2 OCPU / 12 Go / jusqu'à 200 Go, UE, **0 €**), atteinte par le
> Mac via **Cloudflare Access** (0 port entrant, pas de client VPN).

!!! abstract "Une stack, deux environnements"
    Le Mac garde sa stack locale pour le **dev hors-ligne + la parité dev/prod** ; la box Oracle fait
    tourner la copie **prod always-on**. Même `docker-compose.yml`, différencié uniquement par un overlay
    `docker-compose.prod.yml`. Sur la box, `.env` **est** l'env de prod (déchiffré depuis `.env.prod.sops`).
    Le plan d'exécution complet + le suivi se trouvent dans
    [`deploy/PLAN.md`](https://github.com/KanmegneTabouguie/shared-infra/blob/main/deploy/PLAN.md).

!!! note "Pourquoi Oracle, pas Contabo (pivot 2026-12-08)"
    Une révision antérieure visait un **Contabo VPS 8** payant (amd64, 24 Go, ~18 €/mois). Le substrat est
    passé à l'**Always-Free A1** d'Oracle (arm64, 12 Go, 0 €, always-on, sans mise en veille) — mêmes
    objectifs, coût nul. Tout le plan se transpose sans changement, sauf le provider Terraform
    (`contabo` → `oci`) et le redimensionnement 12 Go (Postgres+pgvector sur la box, Qdrant retiré, NATS
    opt-in). Voir [ADR 0001](adr/0001-two-substrates.md) (pourquoi ce substrat) et
    [ADR 0002](adr/0002-db-on-box-pgvector-neon-deferred.md) (le dimensionnement DB). Effet de bord
    agréable : le Mac (dev) et la box A1 (prod) sont **tous deux arm64**, donc aucun build multi-arch.

---

## Pourquoi un serveur de prod

Pour acquérir une **vraie expérience d'infra de production** — un hôte Linux public durci, des données
always-on avec des sauvegardes off-site testées, un réseau overlay privé, une exposition publique
*identity-aware*, et des déploiements pilotés par la CI — **sans abandonner shared-infra**. Le serveur
fait tourner les mêmes capacités mutualisées ; les data-engines sensibles à la latence (Postgres/pgvector,
Redis) vivent désormais à côté des apps de prod, et les tiers lourds/occasionnels restent **cloud-free UE**
(Azure + Anthropic, Grafana Cloud, Langfuse, Resend, R2) exactement comme en dev.

## Ce qui tourne sur le serveur

Cœur always-on + SSO + automatisation (le périmètre `prod`), redimensionné pour la box 12 Go :

| Service | Rôle | `mem_limit` |
|---|---|---|
| Traefik | reverse proxy (cloudflared → `traefik:80` sur le réseau Docker) | 192m |
| Postgres 17 (PostGIS + **pgvector**) | relationnel + vecteur + géo, partagé | 2g |
| Redis | cache/queue partagé (`volatile-lru`, maxmemory 384m) | 512m |
| LiteLLM | une passerelle → Azure + Anthropic | 768m |
| OTel Collector | traces/métriques/logs → Grafana Cloud (+ métriques hôte) | 384m |
| Authentik (server + worker) | IdP OIDC pour Access **et** le SSO applicatif | 1g + 768m |
| n8n | automatisation de workflows (back-end Postgres) | 768m |
| cloudflared | tunnel sortant → `traefik:80` (apps publiques) | 96m |
| access-verifier | valide le JWT Cloudflare Access des routeurs publics | 128m |

Régime permanent ≈ 5 Go sur 12 Go → ~6–7 Go restants pour les tenants. **Opt-in / retiré sur cette box :**
**Qdrant retiré** (les vecteurs utilisent pgvector) ; **NATS en opt-in** (bus de la démo RH uniquement) ;
`safety` (DLP PII Presidio), `ingest` (OCR Indra), `hr` (ERPNext) restent off par défaut.

!!! note "Pas sur le serveur de prod"
    **Vaultwarden** (le break-glass doit vivre hors-serveur), **Qdrant** (pgvector à la place),
    **NATS/ERPNext/Indra/Presidio** en always-on (opt-in), et l'outillage `evals/` + `examples/` (dev/CI
    uniquement, pas du runtime).

## Topologie

```
  Mac M3 — dev (arm64)                      Oracle A1 — prod (arm64, always-on, 0 €)
  ├─ shared-infra (local)                   ├─ shared-infra : Traefik · PG17+pgvector · Redis · LiteLLM
  ├─ conteneurs apps (dev)                  │     · OTel · Authentik · n8n · access-verifier
  └─ DBeaver ──┐                            ├─ conteneurs apps de prod (→ data par nom de service)
               │  cloudflared access        └─ cloudflared (tunnel, sortant) → traefik:80 / ssh / postgres
               │  (TCP/SSH, gardé Access)       sauvegardes → R2 ; métriques hôte+app → Grafana Cloud
               └──────── Cloudflare ────────────┘
  Public : internet → Cloudflare (TLS + Access) → cloudflared → traefik:80 → app   (0 port entrant VPS)
  Admin  : Mac → `cloudflared access` → Cloudflare Access → SSH (ssh.int) / Postgres (db.int) / dashboards
```

## Provisionnement (IaC) — Terraform + Ansible

Le serveur est construit avec une séparation stricte **provisionner → joindre → configurer → exécuter** —
un outil par responsabilité, aucun ne fait le travail d'un autre :

| Couche | Outil | Responsabilité |
|---|---|---|
| **Provisionner** | **Terraform** (provider `oci`) | Instance Oracle A1 + VCN/subnet/security-list ; tunnel/Access/DNS Cloudflare (dont les routes admin SSH + Postgres) ; **état distant R2** |
| **Joindre** | **cloud-init** | *Minimum seulement* — user sudo, clé SSH, `python3`, un mot de passe sudo break-glass (1ʳᵉ prise Ansible = SSH bootstrap ; admin continu = Cloudflare Access) |
| **Configurer** | **Ansible** (depuis le Mac) | durcissement, pare-feu (`DOCKER-USER` v4+v6), Docker, units systemd, clone du dépôt, `make prod-up` |
| **Exécuter** | **Compose + Makefile** | la stack |

```bash
cd terraform && terraform apply          # 0a — instance A1 + edges tunnel/Access/DNS Cloudflare (état dans R2)
# 0b — cloud-init s'exécute au premier boot (clé SSH + python3 + mot de passe sudo break-glass)
cd deploy/ansible && ansible-playbook site.yml --tags provision-config   # 0c — configurer l'hôte
```

!!! note "Règles de conception"
    **Ansible remplace un `bootstrap.sh` écrit à la main** (pas de double source de vérité pour la config
    hôte). **Les secrets restent SOPS+age** — pas d'`ansible-vault` ; les tokens Terraform vivent dans
    `terraform.tfvars` (gitignored) + l'état R2 privé. L'instance porte `prevent_destroy` ; passer aussi la
    tenancy en **Pay-As-You-Go** (reste à 0 € dans les limites free) pour qu'Oracle ne **récupère pas
    l'instance Always-Free inactive**. Le **shape A1 ARM peut renvoyer « Out of host capacity »** —
    réessayer ou choisir un autre availability domain. **Les images custom sont buildées en CI (arm64,
    `ubuntu-24.04-arm`) → `ghcr.io` et *pullées* sur la box** (`compose pull && up`) — et comme le Mac est
    aussi arm64, un `docker build` local produit la même image (pas de buildx). Les images tierces viennent
    de leurs propres registres, inchangées.

## Modèle de sécurité

!!! danger "Le pare-feu, c'est `DOCKER-USER`, pas ufw"
    Docker publie les ports via ses propres chaînes iptables **avant** ufw : ufw ne peut donc pas protéger
    un port publié. La prod applique le filtrage dans la chaîne **`DOCKER-USER`**, en **`iptables` ET
    `ip6tables`** (la box a une IPv6 publique) :

    ```
    -A DOCKER-USER -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
    -A DOCKER-USER -i <nic-publique> -m conntrack --ctstate NEW -j DROP   # vérifier la NIC : ip -br a
    -A DOCKER-USER -j RETURN
    ```

    Dropper les connexions **NEW sur la NIC publique** garde l'**egress** des conteneurs fonctionnel
    (le tunnel sortant cloudflared, LiteLLM→Azure, R2, OTel). Un seul mécanisme. Les **Security Lists /
    NSG du VCN Oracle** sont une couche *supplémentaire* au bord du cloud (egress-only en régime permanent).

- **0 port public entrant.** Les apps publiques n'atteignent Traefik que via le **Cloudflare Tunnel**
  (cloudflared est sortant) ; le TLS se termine au bord Cloudflare et **Access** garde chaque hostname.
- **Access non contournable en interne.** Les routeurs Traefik publics exécutent le forward-auth
  `access-verifier` qui **valide cryptographiquement le JWT `Cf-Access-Jwt-Assertion`** (signature + `aud`
  par app). Sur cette box, les ports hôte restent *publiés mais pare-feutés* plutôt que dé-publiés — même
  posture (tunnel-only + gardé par JWT) via pare-feu + forwardAuth. Voir
  [ADR 0003](adr/0003-ingress-firewall-forwardauth.md).
- **Authentik = la seule app exposée à Internet** (son flux OIDC doit atteindre le navigateur, donc *en
  amont* d'Access). Gardé à jour ; Access a un **login de secours par code e-mail** et n8n/Grafana gardent
  des comptes **admin locaux** pour qu'une panne d'Authentik ne verrouille pas tout.
- **L'admin passe par Cloudflare Access uniquement.** SSH (`ssh.int`), Postgres pour DBeaver (`db.int`)
  et les dashboards sont des **hostnames privés du tunnel gardés par Access (SSO)** — atteints via
  `cloudflared access ssh/tcp`, jamais un port public. Le TLS se termine au bord Cloudflare, donc **pas
  de LE/DNS-01 interne** à gérer. Pas de VPN/Tailscale ; la seule entrée autorisée par le pare-feu hôte
  est le bridge Docker → hôte `:22` (pour que le conteneur cloudflared serve la route SSH gardée par Access).
- **Secrets :** SOPS+age avec une **clé age propre au serveur** (le `.env` de dev reste Mac-only) ; le
  serveur clone avec une **deploy key en lecture seule** et n'écrit jamais dans git.
- **Le break-glass vit hors-serveur :** le coffre de secrets de référence + la clé age offline sont
  ailleurs ; sur le serveur, le secours est la **console série Oracle Cloud Console + un mot de passe sudo
  local**.

## DBeaver — un client, les deux bases

DBeaver reste sur le Mac. La prod passe par un proxy TCP Cloudflare Access (gardé SSO), pas un port public :

```bash
cloudflared access tcp --hostname db.int.kanmegne.com --url 127.0.0.1:5433   # ouvre un proxy local auth. Access
```

| | Hôte (dans DBeaver) | Rôle | SSL | Marquée |
|---|---|---|---|---|
| **dev** | `localhost:5432` | par projet | `disable` | — |
| **prod** | `127.0.0.1:5433` (via `cloudflared access`) | `<proj>_ro` (lecture seule par défaut) | `prefer` | **Production** (rouge, confirmation avant exécution) |

Postgres a **0 port public** — joignable seulement par le tunnel gardé par Access (`db.int`), donc la
connexion exige d'abord un login Access. Le rôle par défaut est le lecture-seule `<proj>_ro`.

## Sauvegardes — vrai 3-2-1

Chaque nuit sur le serveur : `pg_dumpall` (couvre n8n, Authentik, les embeddings pgvector et chaque tenant
— tout est dans Postgres) → **chiffré age vers une clé de backup hors-serveur** → **R2** (bucket object-lock
+ expiration lifecycle, token restreint). Si le service opt-in `nats` est activé, ajouter
`nats stream backup HR_LIFECYCLE`. Un **pull hebdomadaire vers le Mac** est la 3ᵉ copie. Un **drill de
restauration mensuel tourne sur le Mac** (le serveur ne peut pas déchiffrer ses propres sauvegardes, par
conception), restaurant Postgres dans une DB dev jetable et vérifiant les compteurs de lignes.

!!! note "Pas de snapshot Qdrant ici"
    Les vecteurs vivent dans Postgres (pgvector), donc le `pg_dumpall` les capture déjà — une seule
    sauvegarde couvre toute la couche de données. (Si un tenant à gros corpus adopte Qdrant Cloud, ce
    fournisseur gère ses propres sauvegardes.)

## Placement d'hébergement — Vercel (frontend) vs VPS (backend + données)

Les frontends vont sur **Vercel** autant que possible ; le VPS est surtout **backend + couche de données
privée** :

- **Frontend (SPA / statique / SSR appelant une API) → Vercel** — CDN + edge, déploiements de preview,
  Hobby gratuit (non-commercial).
- **Backend, workers, tout ce qui a besoin de la couche de données privée → le VPS.** Postgres/pgvector/
  Redis/LiteLLM n'ont **aucun port public** (internes au réseau Docker, gardés par Access) — **Vercel ne
  peut pas les joindre directement**, donc seul le code sur le serveur y accède.
- **Monolithe (frontend+backend fusionnés) → toute l'app sur le VPS.**

!!! tip "Test décisif"
    *A-t-il besoin d'un accès direct à la couche de données privée ?* **Oui → VPS. Non → Vercel.**

```
  Navigateur → Vercel (frontend) ──fetch──▶ api.<proj>.kanmegne.com ─▶ Cloudflare Tunnel ─▶ backend VPS ─▶ données privées
```

L'API backend est une **app publique via le tunnel** (`api.<proj>.kanmegne.com`) avec **sa propre auth
JWT** (pas Cloudflare Access), et son **`ALLOWED_ORIGINS`/CORS inclut l'origine Vercel**. DNS : l'hôte du
frontend → Vercel (CNAME), `api.*` → le tunnel. La config frontend vit dans le **système d'env de Vercel**,
pas SOPS. Les frontends hébergés sur Vercel consomment **0 RAM du VPS**.

## Capacité & montée en charge

Un **tenant** ne fait tourner que *ses propres* conteneurs applicatifs ; il emprunte le Postgres partagé
(1 DB+rôle), un schéma pgvector, Redis (1 DB logique), LiteLLM et OTel. Voir la
[taxonomie des tenants (Workloads)](workloads.md) (`enterprise` / `startup` / `ai`). Après le socle partagé
de ~5 Go, il reste **~6–7 Go** pour les tenants — soit environ **~8–12 légers, ~4–6 moyens, ou ~2–3 lourds**
(classe Retrieva, 3 conteneurs de box ≈ 1,5–2 Go avec son frontend sur Vercel).

- **`mem_limit` sur chaque conteneur de tenant** (comme les services partagés) — packing déterministe,
  aucune app ne peut OOM-killer Postgres. Ordre de grandeur : web/API `256–512m`, worker `256m`.
- **Le premier plafond, ce sont les connexions Postgres, pas la RAM.** `max_connections=100` ; chaque pool
  de tenant en prend 10–20 → ~5–8 tenants actifs. Ajouter un **pgbouncer** partagé (pooling transaction)
  au-delà de ~6 tenants et les pointer vers `pgbouncer:6432` — double à peu près le compte.
- **Les vecteurs croissent avec la taille du corpus, pas les tenants** — pgvector partage le `2g` de
  Postgres ; un tenant à gros corpus peut passer sur Qdrant Cloud (free) ou le profil `qdrant` on-box
  (coûte ~3 Go, serré sur 12 Go).

!!! info "Pas besoin de load balancer"
    **Traefik équilibre déjà la charge entre les répliques** d'un service (lancer N répliques d'un backend
    chargé et il fait du round-robin + health-checks). Un LB externe/edge ne sert que pour **≥2 nœuds** et
    vivrait chez **Cloudflare Load Balancing** — et un LB seul n'apporte **aucune HA** sur un seul serveur.
    Ordre de scaling : plus de répliques → **déporter la DB vers [Neon](adr/0002-db-on-box-pgvector-neon-deferred.md)**
    (libère ~2 Go) → augmenter les OCPU/RAM du A1 Flex (dans les limites free) ou ajouter une 2ᵉ VM
    Always-Free → un 2ᵉ nœud + Cloudflare LB + Postgres répliqué *seulement* si une vraie HA devient
    nécessaire (un projet séparé, bien plus gros).

**Retrieva** (un vrai produit, pré-lancement) est le tenant de référence, **scindé** : son **frontend
tourne sur Vercel**, et **backend + crew + worker tournent sur le VPS** (3 conteneurs, car ils ont besoin
de la couche de données privée). Prod-ifié : vrais secrets (pas ses défauts dev `JWT`/`ENCRYPTION_KEY`),
API backend sur `api.retrieva.kanmegne.com` (tunnel, auth JWT applicative) avec `ALLOWED_ORIGINS` =
l'origine frontend Vercel, marqueurs de télémétrie `production`, un mot de passe DB fort + un rôle
`retrieva_ro`, pgvector pour les embeddings, et des `mem_limit` sur les trois conteneurs du serveur
(frontend = 0 RAM VPS). Détails :
[`workloads/startup/`](https://github.com/KanmegneTabouguie/shared-infra/tree/main/workloads/startup).

## L'exploiter

```bash
# Sur le serveur (clone de ce dépôt, deploy key en lecture seule — `.env` est l'env de prod déchiffré) :
make prod-up        # cœur + Authentik + n8n + cloudflared, avec docker-compose.prod.yml
make prod-ps        # statut
make prod-logs      # suivre les logs
make prod-down      # arrêter (volumes préservés)

# Secrets (valeurs de prod, chiffrées vers les clés age Mac + serveur) :
make prod-secrets-edit        # déchiffre → $EDITOR → re-chiffre

# Déployer un changement (depuis le Mac, SSH via Cloudflare Access — aussi le chemin CI) :
cd deploy/ansible && ansible-playbook site.yml --tags deploy   # git pull + make prod-up
```

Voir [Démarrage](getting-started.md) pour le workflow de dev et [Secrets & Vaultwarden](secrets.md) pour
le modèle SOPS+age. **Détail d'exécution, suivi par phase et historique des revues de sécurité :**
[`deploy/PLAN.md`](https://github.com/KanmegneTabouguie/shared-infra/blob/main/deploy/PLAN.md).
