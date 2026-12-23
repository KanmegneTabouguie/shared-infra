# Operator Notes — shared-infra (dev Mac + prod Contabo)

> **Ta référence perso pour opérer / débugger / étendre** — avec ou sans agent.
> Design détaillé : `deploy/PLAN.md` + `docs/production.md` + `docs/adr/`. Ici = le "comment je fais
> concrètement / comment je débugge". Dernière maj : 2026-12-11.

## 1. C'est quoi (30 s)
Un **stack Docker Compose unique** de capacités mutualisées : Postgres+PostGIS+pgvector · Qdrant · Redis ·
LiteLLM (gateway LLM) · OTel · NATS · Authentik (SSO) · n8n · Traefik · cloudflared · access-verifier.
- **dev** = ton Mac. **prod** = VPS **Contabo** (always-on).
- **Connectivité = Cloudflare only** (tunnel + Access). **Pas de Tailscale** (abandonné, ADR 0004).
- Un **tenant** (ex. Retrieva) = ses propres conteneurs qui *empruntent* ces capacités.

## 2. Les deux environnements
| | dev (Mac) | prod (Contabo) |
|---|---|---|
| démarrer | `make infra-up` | `make prod-up` |
| compose | `docker-compose.yml` | `+ docker-compose.prod.yml` |
| env déchiffré | `.env` (depuis `.env.sops`) | `.env` sur la box (depuis `.env.prod.sops`) |
| clé age | Mac : `~/.config/sops/age/keys.txt` | box : sa propre clé (générée dessus) |
| accès admin | localhost | `cloudflared access ssh/tcp` (SSO) |

## 3. Fichiers clés (qui fait quoi)
| Fichier | Rôle |
|---|---|
| `docker-compose.yml` | le stack de base (dev + prod) |
| `docker-compose.prod.yml` | overlay prod : mem_limits, Redis borné, images ghcr, access-verifier, etc. |
| `Makefile` | cibles `infra-*` (dev) + `prod-*` (box) + `secrets-*` |
| `traefik/dynamic.prod/` | routes prod : Authentik public + middleware `access-jwt` (+ template tenant) |
| `access-verifier/` | mini-service qui valide le JWT Cloudflare Access (sig + aud) — forwardAuth Traefik |
| `otel/config.prod.yaml` | OTel prod : `deployment.environment=prod` + hostmetrics → Grafana Cloud |
| `deploy/ansible/` | config de la box : hardening, pare-feu DOCKER-USER v4+v6, Docker, `make prod-up` |
| `deploy/cloud-init.yaml` | reach minimal (écrit pour Oracle ; **Contabo = bootstrap manuel**, voir §4) |
| `terraform/` | `cloudflare-tunnel.tf` (tunnel/Access/DNS) + `oci.tf` (**Oracle, à retirer**) + état |
| `.sops.yaml` | règles SOPS : `.env` (dev, Mac) · `.env.prod` (prod, Mac+box) |
| `scripts/new-project-db.sh` | crée DB + rôle `<proj>` + `<proj>_ro` (DBeaver read-only) |
| `workloads/` | catalogue des tenants (enterprise/startup/ai) + recette d'onboarding |

## 4. Déployer la prod (de zéro, bout en bout)
> Contabo ne fait **pas** de cloud-init (contrairement à Oracle) → un petit bootstrap manuel d'abord.
```bash
# 0. Bootstrap Contabo (une fois) — en root sur la box neuve :
#    adduser deploy ; usermod -aG sudo deploy ; mkdir ~deploy/.ssh ; coller ta clé pub ; apt install -y python3
#    (ou : on le scripte dans deploy/ansible via un play bootstrap)
# 1. Inventaire : deploy/ansible/inventory.ini → ansible_host=<IP Contabo>, ansible_user=deploy
cd deploy/ansible && ansible-galaxy collection install -r requirements.yml
ansible-playbook site.yml --tags provision-config      # hardening + firewall + docker
# 2. Danse de la clé age (1re fois) : le play affiche la clé PUBLIQUE de la box
#    → l'ajouter dans .sops.yaml (2e recipient de la règle .env.prod) sur le Mac
#    → sops updatekeys .env.prod.sops ; git commit/push ; git pull sur la box
# 3. Secrets prod : mettre le CLOUDFLARE_TUNNEL_TOKEN (= terraform output -raw tunnel_token) dans .env.prod.sops
ansible-playbook site.yml --tags deploy                # git pull + make prod-up → apps LIVE
```
**Images custom (amd64 sur Contabo)** : soit la box les build (`compose build`), soit le CI amd64→ghcr.

## 5. Secrets (SOPS + age) — le modèle
- `.env.sops` (dev, chiffré clé Mac) ↔ `.env` via `make secrets-decrypt/encrypt/edit`.
- `.env.prod.sops` (prod, chiffré **Mac + clé box**) ↔ `.env` sur la box via `make prod-secrets-*`.
- La **clé privée de la box ne quitte jamais la box** ; seule sa clé **publique** va dans `.sops.yaml`.
- Clé age Mac : `~/.config/sops/age/keys.txt` (jamais commitée).

## 6. Cloudflare (tunnel / Access / DNS) — déjà créé
- `terraform/cloudflare-tunnel.tf` a créé : le **tunnel**, sa **config** (routes → `traefik:80`, `ssh.int`→host, `db.int`→postgres), **4 DNS CNAME** (`auth`/`api.retrieva`/`db.int`/`ssh.int`), **Access apps** (email OTP pour l'instant ; Authentik IdP = `enable_authentik_idp=true` au 2e apply).
- **Admin** : `cloudflared access ssh --hostname ssh.int.kanmegne.com` · `cloudflared access tcp --hostname db.int.kanmegne.com --url 127.0.0.1:5433` (DBeaver → localhost:5433).
- **Tunnel token** (pour cloudflared sur la box) : `cd terraform && terraform output -raw tunnel_token`.
- ⚠️ **GOTCHA token** : il faut **2 policies** — Account (Tunnel + Access + Email Routing Addresses) **ET** Zone kanmegne.com (**DNS Edit + Email Routing Rules Edit** + Zone Read). Si les écritures *Zone* échouent (`Authentication error 10000`) = la **Zone policy manque**.

## 7. Déployer un changement / ajouter un tenant
- **Changement de config/app** : `cd deploy/ansible && ansible-playbook site.yml --tags deploy` (git pull + prod-up).
- **Nouveau tenant** : `./scripts/new-project-db.sh <tenant> <pass>` → DB + rôles ; puis déployer son overlay (son repo) sur `shared-infra-net` ; ajouter `api.<tenant>.kanmegne.com` au tunnel + une route `traefik/dynamic.prod/<tenant>.yml` (template dans `middlewares.yml`). Frontend → Vercel. Détail : `workloads/README.md`.

## 8. Débugger (symptôme → check)
| Symptôme | Check |
|---|---|
| vérifier le merge compose | `docker compose -f docker-compose.yml -f docker-compose.prod.yml --profile tunnel config` |
| un port est-il exposé public ? | `ss -tlnp` sur la box + `iptables -S DOCKER-USER` / `ip6tables -S DOCKER-USER` |
| apps pas joignables | `docker logs shared-cloudflared` (le tunnel est-il UP ?) + DNS CNAME → `<tunnel>.cfargotunnel.com` |
| 403 sur une app publique | access-verifier : `docker logs shared-access-verifier` (JWT sig/aud) |
| SOPS ne déchiffre pas | clé age présente ? `SOPS_AGE_KEY_FILE` bon ? la bonne recipient dans `.sops.yaml` ? |
| SSH admin KO | le conteneur cloudflared atteint-il host:22 ? (ufw `allow in on docker0 to port 22`) |

## 9. Pipeline CI/CD (chemin de déploiement) — PROUVÉ (2026-12-23)
- **Build images** : CI sur `main` → build amd64 → `ghcr.io/kanmegnetabouguie/<img>:<sha>` (+ cosign/SBOM).
- **Deploy tenant (auto sur merge)** : chaque repo tenant porte son propre `.github/workflows/deploy.yml`.
  Après succès de la CI sur `main` (déclencheur `workflow_run`), il atteint la box — qui n'a **aucun SSH
  public** (ADR 0004) — via **`cloudflared access ssh`**, puis roule l'image : `pull` → `up -d` →
  **health-gate `/api/health`** → **auto-rollback** vers l'image précédente si pas sain (et sort toujours
  en erreur si le déploiement visé a échoué, même après rollback).
  - **Hôte SSH = `retrieva-deploy.kanmegne.com`** — hôte CI dédié, **single-level**. ⚠️ **JAMAIS `ssh.int.*`** :
    2 niveaux → non couvert par l'Universal SSL (`*.kanmegne.com` = 1 niveau) → **pas de cert edge → échec
    `tls: handshake failure`**. L'ingress tunnel + l'app Access `ci_deploy_ssh` + la policy service-token
    sont dans `terraform/cloudflare-tunnel.tf`.
  - **Auth Access = service token** `ci_deploy` (outputs TF `ci_deploy_client_id` / `ci_deploy_client_secret`)
    → variables d'env `TUNNEL_SERVICE_TOKEN_ID` / `TUNNEL_SERVICE_TOKEN_SECRET` que `cloudflared access ssh`
    lit tout seul. Le token est déjà dans la policy `allow` de l'app `ci_deploy_ssh` (réutilisable par tous les tenants).
  - **Auth SSH = clé dédiée** du user `deploy` (une clé par tenant, posée dans `~deploy/.ssh/authorized_keys`),
    avec `-o IdentitiesOnly=yes -o BatchMode=yes` (sinon le runner propose d'autres identités → `Too many
    authentication failures` avant d'essayer la bonne clé, puis fallback mot de passe).
  - **Secrets du repo tenant** : `CF_ACCESS_CLIENT_ID`, `CF_ACCESS_CLIENT_SECRET`, `BOX_SSH_PRIVATE_KEY`.
    Vars optionnelles : `BOX_SSH_HOST` (déf. `retrieva-deploy.kanmegne.com`), `BOX_SSH_USER` (déf. `deploy`).
  - **Réfs** : `retrieva-app/retrieva-backend/.github/workflows/deploy.yml` et
    `ktayl-iam/.github/workflows/deploy.yml` (+ `ktayl-iam/deploy/remote-deploy.sh` = le script pull/up/health/
    rollback exécuté *sur la box*). Frontends → Vercel (0 RAM box).
- **Deploy de shared-infra lui-même** : `ansible-playbook site.yml --tags deploy` (même route Access SSH).

## 10. Statut (fait / à faire)
- ✅ **Fait** : tout le code (compose prod, Ansible, Terraform Cloudflare, docs, access-verifier). **Ressources Cloudflare créées** (tunnel/DNS/Access/email). Terraform validé.
- ⏳ **En cours** : box **Contabo** en provisioning (1-3 j). Puis bootstrap → ansible → prod-up → apps live.
- 🔜 **À faire** : Phase 2 **backup 3-2-1 → R2** (`backup-to-r2.sh` + timer + restore-drill) · Phase 3 **observabilité** (OTel→Grafana + alertes) · nettoyer `oci.tf` (Oracle abandonné) · remettre mem_limits 24 Go + re-activer Qdrant/NATS.
- ❌ **Abandonné** : **Oracle A1** (capacité jamais dispo) → remplacé par Contabo.

## 11. Journal des pièges (gotchas)
- **Oracle A1** : "Out of host capacity" permanent sur le free tier → abandonné pour Contabo.
- **Token Cloudflare** : besoin Account **+** Zone policy (cf §6).
- **Hook YAML** : rejette les tags Compose `!override`/`!reset` → on a fait le "fix-D" (ports gardés + pare-feu DOCKER-USER + forwardAuth) au lieu de dé-publier les ports (ADR 0003).
- **Archi** : Contabo = **amd64** (Oracle était arm64) → builder les images custom en amd64.
- **Contabo** : provisioning **1-3 j** + **pas de cloud-init** → bootstrap manuel (§4).
- **DBeaver prod** : via `cloudflared access tcp` (pas de port public), rôle `<proj>_ro` par défaut.
- **CD tenant — hôte SSH single-level OBLIGATOIRE** : `ssh.int.kanmegne.com` (2 niveaux) n'a **pas** de cert
  edge (Universal SSL ne couvre qu'1 niveau de sous-domaine) → `cloudflared access ssh` échoue en
  `tls: handshake failure` (depuis n'importe quel runner). Utiliser l'hôte CI dédié single-level
  `retrieva-deploy.kanmegne.com`. Diagnostic : `openssl s_client -connect <host>:443` → `no peer certificate`
  sur le 2-niveaux vs `verify return:1` sur le single-level. cf §9.
- **CD tenant — `-o IdentitiesOnly=yes`** : sans ça le runner propose plusieurs identités → la box coupe en
  `Too many authentication failures` **avant** d'essayer la clé `-i` (même valide), puis fallback mot de passe.
  Ajouter aussi `-o BatchMode=yes` (pas d'invite mot de passe). Clé de deploy **dédiée par tenant** (pas la clé
  perso), posée dans `~deploy/.ssh/authorized_keys`.

## 12. Contabo — compte / facturation / GTC (l'essentiel à retenir)
> Source : Conditions générales Contabo (déc. 2025). Résumé des clauses qui comptent pour nous.

- **💳 Paiement = AUTOMATIQUE sur la carte** (GTC 4(4)) : prélevé à l'échéance sur la Visa enregistrée.
  **Rien à payer à la main** (le paiement manuel ne concerne que le virement bancaire).
- **🔁 Renouvellement automatique** (GTC 5(1)(2)) : terme 1 mois **reconduit tout seul**. **Pour arrêter =
  résilier avec ~4 semaines de préavis** avant la fin du terme, via **my.contabo.com** ou email/fax.
- **⚠️ Défaut de paiement** (GTC 4(12)) : suspension du service → **réattribution du serveur = PERTE DE
  DONNÉES possible** + **frais de réactivation**. → garder la carte valide / le solde ok.
- **💶 Hausse de prix** (GTC 4(9)) : possible ; **ton silence = accord** ; sinon droit de résiliation spécial.
- **💾 Backup = MA responsabilité** (GTC 3(7)) : Contabo ne sauvegarde **rien** sauf Auto Backup acheté →
  d'où notre **3-2-1 vers R2** (§10 des notes / PLAN Phase 2).
- **🔐 Sécurité + admin du serveur = MOI** (GTC 10) : Contabo n'a **pas** accès au serveur ; patcher/
  sécuriser = mon job → d'où le **durcissement Ansible + pare-feu DOCKER-USER**.
- **📶 Uptime** : 99,9 % de connectivité physique/an (hors maintenance) — **pas un SLA fort** ; 1 nœud = **pas de HA**.
- **🚫 Usage interdit** (GTC 9) : pas de spam, pas de TOR, pas de scripts qui surchargent → blocage possible.
- **🪪 Vérif d'identité** possible (GTC 3(4)). **Rétractation 14 j** consommateur (GTC 5(5), hors domaines).
- **Résilier** : my.contabo.com (ou email), **préavis 4 semaines** ; droit français/allemand, juridiction Munich.
