# E-mail (Cloudflare Email Routing + Resend)

> **Statut : partiellement en place.** Le sortant (Resend) est déjà utilisé par Retrieva ; cette page
> ajoute la moitié **entrante** (Cloudflare Email Routing → Gmail) et bascule toute la capacité sur le
> domaine de marque **`kanmegne.com`** (les anciens `devandre.sbs` / `retrieva.online` sont retirés). Une
> capacité, deux sens, zéro conteneur mail — consommée par le **dev** maintenant et le **VPS Contabo** plus tard.

!!! abstract "La forme en une ligne"
    **Recevoir** tout `@kanmegne.com` → forward vers une seule boîte Gmail (Cloudflare, gratuit).
    **Envoyer** les mails applicatifs → Resend (1 clé partagée, `from` par projet). **Répondre** en
    `contact@kanmegne.com` depuis Gmail (send-as via le SMTP Resend). Pas de serveur de boîtes, pas de
    serveur mail local — l'e-mail est une capacité 100 % cloud, comme Resend et R2.

## Pourquoi cette forme

Faire tourner un serveur mail (Postfix/Dovecot/Stalwart) pour un lab solo multi-projets = que du coût pour
aucun gain : délivrabilité, spam, patches, stockage. On sépare plutôt les deux vrais besoins et chaque
service cloud gratuit fait un seul job :

- **Entrant (mail humain) :** `contact@`, `admin@`, `support@` — et tout le reste — doit *arriver quelque
  part où un humain lit*. → **Cloudflare Email Routing** forward chaque adresse du domaine vers le Gmail du propriétaire.
- **Sortant (mail machine) :** confirmations d'inscription, resets de mot de passe, alertes, digests. →
  **Resend** (API REST + SMTP), 1 clé partagée, `from` scopé par projet.

Comme chaque projet vit en **sous-domaine gratuit de `kanmegne.com`**, une zone + un domaine Resend
couvrent une infinité de projets à coût quasi nul — pas de domaine par projet, pas de frais par boîte.

## Le modèle — deux sens, une zone

| Sens | Provider | Ce qu'il possède | Enregistrements DNS sur `kanmegne.com` |
|---|---|---|---|
| **Entrant** | Cloudflare Email Routing | catch-all + adresses de rôle → Gmail | **MX** racine + **SPF** racine (gérés par Cloudflare) |
| **Sortant** | Resend | envoi transactionnel, `from`/tag par projet | `send.` **MX** + `send.` **SPF**, `resend._domainkey` **DKIM**, `_dmarc` |
| **Répond-as** | Gmail « Send mail as » ↔ SMTP Resend | les réponses humaines affichent `contact@kanmegne.com` | (aucun — réutilise la config d'envoi Resend) |

!!! danger "La règle de coexistence — pourquoi entrant et sortant ne se battent pas"
    Une zone DNS a **un seul MX racine** et devrait avoir **un seul SPF racine**. Cloudflare Email Routing
    réclame les deux pour la *réception*. Donc Resend ne doit **pas** ajouter un second MX racine ni un
    second SPF racine — sinon l'entrant casse et le SPF devient invalide. La solution : vérifier Resend sur
    le **sous-domaine return-path `send.kanmegne.com`**. Le MX + SPF de Resend vivent sous `send.` (le
    domaine MAIL FROM / bounce), sa **DKIM** signe en `d=kanmegne.com` via `resend._domainkey.kanmegne.com`,
    et **DMARC** est un unique TXT `_dmarc.kanmegne.com`. Le SPF est vérifié contre le domaine MAIL FROM
    (`send.kanmegne.com`) → le SPF Resend ; la DKIM s'aligne sur la racine → DMARC passe. **MX/SPF racine =
    Cloudflare ; Resend = sous-domaine `send.`.** Aucune collision. (C'est aussi pourquoi **Zoho / toute
    boîte hébergée est exclue** — elle saisirait le MX racine et entrerait en conflit avec le Routing.)

## Isolation par projet (1 clé, `from`/tag scopés)

Comme le modèle 1-clé-maître de LiteLLM, l'e-mail utilise **une seule `RESEND_API_KEY` partagée** et
isole par projet au niveau **adresse `from` + `tags` Resend** — pas une clé par projet :

| Projet | `from` sortant | `tag` Resend | Adresses de rôle entrantes → Gmail |
|---|---|---|---|
| défaut / partagé | `noreply@kanmegne.com` | `app:shared` | `contact@`, `admin@`, `support@` |
| retrieva | `noreply@retrieva.kanmegne.com` | `app:retrieva` | `support@` *(optionnel)* |
| `<proj>` | `noreply@<proj>.kanmegne.com` | `app:<proj>` | `<proj>@` *(optionnel, via catch-all)* |

N'importe quel `from` en sous-domaine fonctionne car la DKIM de `kanmegne.com` signe tout l'arbre du
domaine ; un nouveau projet ne demande **aucun DNS** — juste une nouvelle chaîne `from` et un `tag`. Le
catch-all fait que `n-importe-quoi@kanmegne.com` arrive déjà dans Gmail, donc l'adresse entrante d'un
nouveau projet est gratuite aussi.

## Contrat de consommation (ce que lisent les apps)

Les apps consomment le `../shared-infra/.env` partagé (via `--env-file`). Les variables e-mail :

| Var | Signification |
|---|---|
| `RESEND_API_KEY` | l'unique clé Resend partagée (vide en dev → l'envoi est un no-op en local) |
| `EMAIL_FROM` | enveloppe `from` par défaut canonique `noreply@kanmegne.com` |
| `RESEND_FROM_EMAIL` | **alias de `EMAIL_FROM`** — la var réellement lue par le `emailService.ts` de Retrieva. Garder les deux à la même valeur (réconciliation zéro-churn ; une app peut lire l'une ou l'autre) |
| `RESEND_FROM_NAME` | nom d'affichage optionnel (ex. `Retrieva`) |
| `RESEND_REPLY_TO` | `contact@kanmegne.com` — les réponses reviennent vers Gmail via Cloudflare |

L'entrant ne demande **aucune variable** — c'est de la config DNS/dashboard pure côté Cloudflare.

## Runbook de mise en place (une fois)

À faire une fois, dans l'ordre. Prérequis : `kanmegne.com` est sur Cloudflare (nameservers délégués).

### 1. Cloudflare Email Routing (entrant)
1. Cloudflare → `kanmegne.com` → **Email → Email Routing → Enable**.
2. **Adresse de destination :** ajouter `kanmegnea@gmail.com` → Cloudflare envoie un lien de confirmation → cliquer.
3. **Règles :** ajouter un **catch-all → `kanmegnea@gmail.com`**, plus `contact@`, `admin@`, `support@`
   explicites → même Gmail.
4. Cloudflare ajoute automatiquement le **MX** racine (`route1/2/3.mx.cloudflare.net`) + le **SPF** racine. Laisser tel quel.

### 2. Resend (sortant)
1. Créer le **nouveau** compte Resend (dashboard — pas d'API pour amorcer la 1re clé).
2. **Add Domain** `kanmegne.com` → Return-Path personnalisé **`send`** (→ `send.kanmegne.com`).
3. Resend affiche les enregistrements : `send` **MX**, `send` **SPF** TXT, `resend._domainkey` **DKIM**,
   `_dmarc` **TXT**. Les ajouter dans **Cloudflare DNS** (ne **pas** ajouter de MX ni SPF racine).
4. **Verify** → attendre le vert.
5. Créer **une** clé API → la coller dans `make secrets-edit` (→ `.env.sops`). Plus tard, la même clé va
   dans `.env.prod.sops` pour le VPS.

### 3. Répond-as Gmail (send-as via SMTP Resend)
1. Gmail → **Paramètres → Comptes → Envoyer des e-mails en tant que → Ajouter une adresse**.
2. Adresse `contact@kanmegne.com`.
3. **SMTP :** serveur `smtp.resend.com`, port **587** (TLS), utilisateur `resend`, mot de passe = une clé API Resend.
4. Gmail envoie un code de vérification à `contact@kanmegne.com` → Cloudflare Routing le livre dans Gmail →
   saisir le code. Répéter par adresse souhaitée (`support@`, etc.).

## Vérification

```bash
dig +short MX  kanmegne.com                 # → route{1,2,3}.mx.cloudflare.net (entrant)
dig +short TXT kanmegne.com | grep spf      # → EXACTEMENT UN v=spf1 ..._spf.mx.cloudflare.net
dig +short MX  send.kanmegne.com            # → return-path Resend/SES
dig +short TXT resend._domainkey.kanmegne.com   # → DKIM présent
```

- Dashboard Resend : domaine **Verified**.
- **Sortant :** envoyer via l'API Resend `from: noreply@kanmegne.com` → ça arrive, et les en-têtes / un
  outil type mail-tester affichent **DKIM pass · SPF pass · DMARC pass**.
- **Entrant :** envoyer depuis un compte externe vers `contact@kanmegne.com` → arrive dans Gmail.
- **Répond-as :** répondre dans Gmail → le destinataire voit `contact@kanmegne.com` comme expéditeur.

## Déploiement (additif)

1. Monter l'entrant (Routing) + le sortant (Resend) sur `kanmegne.com` selon le runbook.
2. Pointer les consommateurs sur le nouveau `from` (`.env` + Retrieva `RESEND_FROM_EMAIL=noreply@retrieva.kanmegne.com`).
3. En **prod**, les mêmes enregistrements sont déclarés dans `terraform/cloudflare.tf` (règles Email
   Routing + enregistrements de vérification Resend) pour que le VPS hérite de la capacité — voir
   [Production (VPS Contabo)](production.md).
4. Une fois le mail vérifié sur `kanmegne.com`, retirer `devandre.sbs` / `retrieva.online` (auto-renew off).

Voir [Services](services.md), [Secrets & Vaultwarden](secrets.md) et [Production (VPS Contabo)](production.md).
