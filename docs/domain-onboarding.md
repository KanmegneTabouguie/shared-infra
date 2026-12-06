# Domain Onboarding Playbook (Namecheap → Cloudflare → email → Vercel)

> **What this is.** The end-to-end, repeatable recipe for standing up a new brand domain: buy it cheap,
> put DNS on Cloudflare, wire email (receive + send + reply-as) and web hosting, and retire an old domain.
> Worked example throughout: **`kanmegne.com`** (the brand keeper). Follow it verbatim for the next domain.

!!! abstract "The strategy this encodes (why so few domains)"
    **One permanent keeper `.com`; every project is a free subdomain; a project gets its own domain only
    when it earns money.** Domain spend follows revenue. Never buy a domain per project. See the
    cost rationale in the sections below.

---

## Phase 1 — Buy the domain (Namecheap)

1. **Pick a flat-renewal TLD.** Optimise for the **renewal** price, not the first-year promo.
   - ✅ **`.com`** (~€11–14/yr flat) — universal, recruiter-trusted. First choice for a brand/portfolio.
   - ✅ `.app` / `.dev` (~€14/yr flat, HTTPS-enforced) — good for a product.
   - ❌ **Avoid** `.online`, `.sbs`, `.xyz`, `.site`, `.store`, `.tech`, `.space` — cheap year 1, then
     **~€25–40/yr** renewal (the trap). Avoid `.io` (~€40–60).
2. **Term:** 1 year is fine (no multi-year discount — longer just prepays). Pick 2+ only for set-and-forget.
3. **At checkout, decline every upsell** and keep only:
   - **Domain Privacy (WhoisGuard)** = FREE forever → keep ON.
   - ❌ PremiumDNS (€4.52) — you'll use Cloudflare DNS (free, incl. DDoS + DNSSEC).
   - ❌ Stellar/Web Hosting "free trial" — auto-bills; you host on Vercel + a VPS.
   - ❌ VPN, email hosting, SSL — all covered free elsewhere.
4. **Auto-renew ON** for the keeper (never lose the brand).

---

## Phase 2 — Add the zone to Cloudflare

1. Cloudflare → **Add a site** → enter the domain → **Free** plan.
2. **"Configure AI search, agent, and training policies"** (optional — can skip):
   - **Search → ENABLE** (so Google/Bing index you — critical for a portfolio's SEO).
   - Training / Agents → your call (`disabled` is a fine default).
   - **"I monetize pages that serve ads" → leave UNCHECKED.**
   - **Bot Preference Sync** → leave off (keep your own `robots.txt` authoritative), or on *only* with
     Search enabled (it prepends `robots.txt` with these settings).
3. **Import DNS records → Automatic.** For a brand-new domain there's nothing real to import — only
   Namecheap placeholders, which you'll delete next.

---

## Phase 3 — Clean the imported Namecheap defaults (important)

A freshly-registered Namecheap domain imports **only placeholder records** — delete **all** of them, because
they conflict with the real setup:

| Imported record | What it is | Action |
|---|---|---|
| `A @ → 162.255.119.193` (Proxied) | Namecheap **parking page** | ❌ delete — Vercel supplies the web record |
| `CNAME www → parkingpage.namecheap.com` | Namecheap parking | ❌ delete — Vercel supplies this |
| `MX ×5 → eforward1-5.registrar-servers.com` | Namecheap **email forwarding** | ❌ delete — **conflicts with Cloudflare Email Routing** |
| `TXT "v=spf1 include:spf.efwd.registrar-servers.com ~all"` | Namecheap forwarding **SPF** | ❌ delete — conflicts with Routing + Resend SPF |

Leave the zone **empty**. The real records come later from Vercel (web), Cloudflare Email Routing
(MX + SPF, auto), and Resend (DKIM / `send.` records). **Two sets of MX or two root SPF records break mail** —
that's why the Namecheap mail records must go before enabling Email Routing.

---

## Phase 4 — Point the nameservers (Namecheap) + DNSSEC

1. Cloudflare assigns two nameservers (this account's pair = **`apollo.ns.cloudflare.com`** +
   **`nora.ns.cloudflare.com`** — the same across all its zones).
2. **Namecheap → Domain List → Manage → Nameservers** → change **"Namecheap BasicDNS" → "Custom DNS"** →
   paste both Cloudflare nameservers → **save** (green ✓). (Switching to Custom DNS removes `dns1/dns2.registrar-servers.com`.)
3. **DNSSEC → OFF** at Namecheap (new domains are off by default; confirm). Re-enable from Cloudflare later if wanted.
4. **Skip** Cloudflare's "Only allow Cloudflare IPs at your origin" — that's for self-hosted origins; your
   web origin is Vercel (manages its own edge).
5. Wait for Cloudflare to show the zone **Active** (~15–60 min; Cloudflare emails you). No downtime — nothing is live yet.

---

## Phase 5 — SSL/TLS

Cloudflare issues a **free Universal SSL** covering the apex + first-level subdomains automatically. Keep
SSL/TLS mode at **Full (strict)** for any *proxied* (orange-cloud) record. Note: **Vercel records are
DNS-only (grey cloud)** — Cloudflare doesn't terminate TLS for them (Vercel does), so the SSL mode only
matters for records you actually proxy through Cloudflare.

---

## Phase 6 — Email (receive + send + reply-as)

Full runbook: **[Email](email.md)**. In short, on the now-empty zone:

1. **Inbound — Cloudflare Email Routing:** Email → Email Routing → enable → verify your Gmail destination →
   catch-all + `contact@`/`admin@`/`support@` → Gmail. Cloudflare auto-adds the root MX + SPF.
2. **Outbound — Resend:** add the domain with return-path **`send`** → add the DKIM/`send.` MX+SPF/`_dmarc`
   records in Cloudflare (DNS-only) → verify → one API key → `make secrets-edit` into `.env.sops`.
3. **Reply-as — Gmail:** Send-mail-as `contact@<domain>` via `smtp.resend.com:587` (user `resend`).
4. **Coexistence:** root MX/SPF = Cloudflare; Resend on `send.` → no conflict. **No hosted mailbox (Zoho)** —
   it would seize the root MX.

---

## Phase 7 — Web hosting (Vercel)

1. Vercel → the project → **Settings → Domains** → add `<domain>` (+ `www`).
2. Add the A/CNAME Vercel shows **in Cloudflare as DNS-only (grey cloud)** — Vercel handles its own CDN/SSL.
3. If migrating off an old domain, keep the old one as a **redirect** until it lapses.
4. For a Next.js app, set the canonical base URL env (e.g. `NEXT_PUBLIC_BASE_URL=https://<domain>`).

---

## Phase 8 — Retire the old domain

Once the new domain is verified end-to-end (web loads, mail in + out works), at the old domain's registrar
set **auto-renew OFF** so you're not charged at renewal. It keeps working until expiry. Optionally list a
brandable old domain on a free marketplace (expect nothing).

---

## Quick checklist (copy for the next domain)

- [ ] Buy a **flat-renewal** TLD (.com/.app/.dev); free privacy ON; decline upsells; auto-renew ON
- [ ] Cloudflare → Add site (Free); Search enabled; auto-import DNS
- [ ] **Delete all Namecheap placeholder records** (parking A/CNAME + eforward MX + efwd SPF)
- [ ] Set NS `apollo`+`nora.ns.cloudflare.com` at Namecheap (Custom DNS); DNSSEC off → wait **Active**
- [ ] Email: Routing (in) + Resend (out) + Gmail reply-as — see [Email](email.md)
- [ ] Vercel: add domain (grey-cloud records) + canonical base URL
- [ ] Old domain: auto-renew OFF after cutover verified

See [Email](email.md) and [Production (Contabo VPS)](production.md).
