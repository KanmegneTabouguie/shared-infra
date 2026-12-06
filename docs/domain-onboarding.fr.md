# Playbook d'onboarding de domaine (Namecheap → Cloudflare → e-mail → Vercel)

> **Ce que c'est.** La recette reproductible, de bout en bout, pour monter un nouveau domaine de marque :
> l'acheter pas cher, mettre le DNS sur Cloudflare, câbler l'e-mail (réception + envoi + répond-as) et
> l'hébergement web, puis retirer un ancien domaine. Exemple fil rouge : **`kanmegne.com`** (le domaine
> keeper). À suivre tel quel pour le prochain domaine.

!!! abstract "La stratégie encodée ici (pourquoi si peu de domaines)"
    **Un seul `.com` keeper permanent ; chaque projet = sous-domaine gratuit ; un projet n'a son propre
    domaine que quand il rapporte de l'argent.** La dépense domaine suit le revenu. Jamais un domaine par projet.

---

## Phase 1 — Acheter le domaine (Namecheap)

1. **Choisir un TLD à renouvellement PLAT.** Optimiser le prix de **renouvellement**, pas la promo 1re année.
   - ✅ **`.com`** (~€11–14/an plat) — universel, reconnu recruteurs. Premier choix marque/portfolio.
   - ✅ `.app` / `.dev` (~€14/an plat, HTTPS forcé) — bien pour un produit.
   - ❌ **Éviter** `.online`, `.sbs`, `.xyz`, `.site`, `.store`, `.tech`, `.space` — pas cher an 1 puis
     **~€25–40/an** au renouvellement (le piège). Éviter `.io` (~€40–60).
2. **Durée :** 1 an suffit (pas de remise multi-années — c'est juste du prépaiement).
3. **Au checkout, refuser tous les upsells** et ne garder que :
   - **Domain Privacy (WhoisGuard)** = GRATUIT à vie → ON.
   - ❌ PremiumDNS — tu utiliseras le DNS Cloudflare (gratuit, DDoS + DNSSEC inclus).
   - ❌ Hébergement « essai gratuit » — se facture tout seul ; tu héberges sur Vercel + un VPS.
   - ❌ VPN, email hosting, SSL — tout couvert gratuitement ailleurs.
4. **Auto-renew ON** pour le keeper (ne jamais perdre la marque).

---

## Phase 2 — Ajouter la zone à Cloudflare

1. Cloudflare → **Add a site** → saisir le domaine → plan **Free**.
2. **« Configure AI search, agent, and training policies »** (optionnel — peut être sauté) :
   - **Search → ACTIVER** (pour que Google/Bing t'indexent — critique pour le SEO d'un portfolio).
   - Training / Agents → au choix (`disabled` = bon défaut).
   - **« I monetize pages that serve ads » → laisser DÉCOCHÉ.**
   - **Bot Preference Sync** → laisser off (garder ton `robots.txt` autoritaire), ou on *seulement* avec Search activé.
3. **Import DNS → Automatique.** Pour un domaine neuf, rien de réel à importer — que des placeholders Namecheap, supprimés ensuite.

---

## Phase 3 — Nettoyer les enregistrements Namecheap importés (important)

Un domaine Namecheap fraîchement enregistré n'importe que des **placeholders** — les supprimer **tous**, car
ils entrent en conflit avec le vrai setup :

| Enregistrement importé | Ce que c'est | Action |
|---|---|---|
| `A @ → 162.255.119.193` (Proxied) | **page parking** Namecheap | ❌ supprimer — Vercel fournit le record web |
| `CNAME www → parkingpage.namecheap.com` | parking Namecheap | ❌ supprimer — Vercel fournit ça |
| `MX ×5 → eforward1-5.registrar-servers.com` | **forwarding e-mail** Namecheap | ❌ supprimer — **conflit avec Cloudflare Email Routing** |
| `TXT "v=spf1 include:spf.efwd.registrar-servers.com ~all"` | **SPF** forwarding | ❌ supprimer — conflit avec le SPF Routing + Resend |

Laisser la zone **vide**. Les vrais records viennent ensuite de Vercel (web), Cloudflare Email Routing
(MX + SPF, auto) et Resend (DKIM / records `send.`). **Deux jeux de MX ou deux SPF racine cassent le mail** —
d'où la suppression des records mail Namecheap AVANT d'activer Email Routing.

---

## Phase 4 — Pointer les nameservers (Namecheap) + DNSSEC

1. Cloudflare attribue deux nameservers (la paire de ce compte = **`apollo.ns.cloudflare.com`** +
   **`nora.ns.cloudflare.com`** — identique sur toutes ses zones).
2. **Namecheap → Domain List → Manage → Nameservers** → passer **« Namecheap BasicDNS » → « Custom DNS »** →
   coller les deux nameservers Cloudflare → **sauver** (✓ vert).
3. **DNSSEC → OFF** chez Namecheap (off par défaut sur un domaine neuf ; confirmer). Réactivable depuis Cloudflare plus tard.
4. **Sauter** « Only allow Cloudflare IPs at your origin » — c'est pour un origin auto-hébergé ; ton origin web = Vercel.
5. Attendre que Cloudflare affiche la zone **Active** (~15–60 min ; Cloudflare t'envoie un mail). Zéro downtime — rien n'est live.

---

## Phase 5 — SSL/TLS

Cloudflare émet un **Universal SSL gratuit** couvrant l'apex + les sous-domaines de 1er niveau. Garder le mode
SSL/TLS à **Full (strict)** pour tout record *proxied* (nuage orange). NB : **les records Vercel sont
DNS-only (nuage gris)** — Cloudflare ne termine pas le TLS pour eux (Vercel le fait), donc le mode SSL ne
concerne que les records réellement proxyfiés.

---

## Phase 6 — E-mail (réception + envoi + répond-as)

Runbook complet : **[E-mail](email.md)**. En bref, sur la zone désormais vide :

1. **Entrant — Cloudflare Email Routing :** Email → Email Routing → activer → vérifier la destination Gmail →
   catch-all + `contact@`/`admin@`/`support@` → Gmail. Cloudflare ajoute le MX + SPF racine.
2. **Sortant — Resend :** ajouter le domaine avec return-path **`send`** → ajouter les records DKIM/`send.` MX+SPF/`_dmarc`
   dans Cloudflare (DNS-only) → verify → une clé API → `make secrets-edit` dans `.env.sops`.
3. **Répond-as — Gmail :** Send-mail-as `contact@<domaine>` via `smtp.resend.com:587` (user `resend`).
4. **Coexistence :** MX/SPF racine = Cloudflare ; Resend sur `send.` → aucun conflit. **Pas de boîte hébergée (Zoho)** — elle saisirait le MX racine.

---

## Phase 7 — Hébergement web (Vercel)

1. Vercel → le projet → **Settings → Domains** → ajouter `<domaine>` (+ `www`).
2. Ajouter le A/CNAME indiqué par Vercel **dans Cloudflare en DNS-only (nuage gris)** — Vercel gère son propre CDN/SSL.
3. Si migration depuis un ancien domaine, garder l'ancien en **redirection** jusqu'à expiration.
4. Pour une app Next.js, définir l'URL de base canonique (ex. `NEXT_PUBLIC_BASE_URL=https://<domaine>`).

---

## Phase 8 — Retirer l'ancien domaine

Une fois le nouveau domaine vérifié de bout en bout (web OK, mail in + out OK), chez le registrar de l'ancien
domaine mettre **auto-renew OFF** pour ne pas être facturé au renouvellement. Il marche jusqu'à expiration.

---

## Checklist rapide (à copier pour le prochain domaine)

- [ ] Acheter un TLD à **renouvellement plat** (.com/.app/.dev) ; privacy ON ; refuser les upsells ; auto-renew ON
- [ ] Cloudflare → Add site (Free) ; Search activé ; import DNS auto
- [ ] **Supprimer tous les placeholders Namecheap** (parking A/CNAME + MX eforward + SPF efwd)
- [ ] NS `apollo`+`nora.ns.cloudflare.com` chez Namecheap (Custom DNS) ; DNSSEC off → attendre **Active**
- [ ] E-mail : Routing (in) + Resend (out) + Gmail répond-as — voir [E-mail](email.md)
- [ ] Vercel : ajouter le domaine (records en nuage gris) + URL de base canonique
- [ ] Ancien domaine : auto-renew OFF après cutover vérifié

Voir [E-mail](email.md) et [Production (VPS Contabo)](production.md).
