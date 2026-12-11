# Email (Cloudflare Email Routing + Resend)

> **Status: LIVE on `kanmegne.com` (verified end-to-end 2026-12-06).** Inbound (Cloudflare Email Routing →
> Gmail), outbound (Resend, DKIM/SPF/DMARC pass) and reply-as (Gmail Send-mail-as via Resend SMTP) are all
> verified. The old `devandre.sbs` / `retrieva.online` are being retired. One capability, two directions,
> zero mail containers — consumed by **dev** now and the **Oracle prod** box later.

!!! abstract "The shape in one line"
    **Receive** anything `@kanmegne.com` → forward to one Gmail inbox (Cloudflare, free). **Send** app mail
    → Resend (one shared key, per-project `from`). **Reply** as `contact@kanmegne.com` from Gmail (send-as
    via Resend SMTP). No mailbox host, no local mail server — email is a pure cloud capability like Resend
    and R2.

## Why this shape

Running a mail server (Postfix/Dovecot/Stalwart) for a solo multi-project lab is all cost and no benefit:
deliverability, spam, patching, storage. Instead we split the two real needs and let free cloud services
each do one job:

- **Inbound (human mail):** `contact@`, `admin@`, `support@` — and anything else — must *arrive somewhere a
  human reads*. → **Cloudflare Email Routing** forwards every address on the domain to the owner's Gmail.
- **Outbound (machine mail):** signup confirmations, password resets, alerts, digests. → **Resend** (REST
  API + SMTP), one shared key, `from` scoped per project.

Because every project lives as a **free subdomain of `kanmegne.com`** (see the domain strategy), one zone
+ one Resend domain cover unlimited projects at near-zero cost — no per-project domain, no per-mailbox fee.

## The model — two directions, one zone

| Direction | Provider | What it owns | DNS records on `kanmegne.com` |
|---|---|---|---|
| **Inbound** | Cloudflare Email Routing | catch-all + role addresses → Gmail | root **MX** + root **SPF** (Cloudflare-managed) |
| **Outbound** | Resend | transactional send, per-project `from`/tag | `send.` **MX** + `send.` **SPF**, `resend._domainkey` **DKIM**, `_dmarc` |
| **Reply-as** | Gmail "Send mail as" ↔ Resend SMTP | human replies show `contact@kanmegne.com` | (none — uses the Resend send setup) |

!!! danger "The coexistence rule — why inbound and outbound don't fight"
    A DNS zone has **one root MX** and should have **one root SPF**. Cloudflare Email Routing claims both
    for *receiving*. So Resend must **not** add a second root MX or a second root SPF — if it did, inbound
    would break and SPF would become invalid. The fix: verify Resend on the **`send.kanmegne.com`
    return-path subdomain**. Resend's MX + SPF live under `send.` (the MAIL FROM / bounce domain), its
    **DKIM** signs with `d=kanmegne.com` via `resend._domainkey.kanmegne.com`, and **DMARC** is a single
    `_dmarc.kanmegne.com` TXT. SPF is checked against the MAIL FROM domain (`send.kanmegne.com`) → Resend's
    SPF; DKIM aligns on the root → DMARC passes. **Root MX/SPF = Cloudflare; Resend = `send.` subdomain.**
    They never collide. (This is also why **Zoho / any hosted mailbox is out** — it would seize the root MX
    and conflict with Routing.)

## Per-project isolation (one key, scoped `from`/tag)

Like LiteLLM's one-master-key model, email uses **one shared `RESEND_API_KEY`** and isolates per project at
the **`from` address + Resend `tags`** level — not a key per project:

| Project | Outbound `from` | Resend `tag` | Inbound role addresses → Gmail |
|---|---|---|---|
| default / shared | `noreply@kanmegne.com` | `app:shared` | `contact@`, `admin@`, `support@` |
| retrieva | `noreply@retrieva.kanmegne.com` | `app:retrieva` | `support@` *(optional)* |
| `<proj>` | `noreply@<proj>.kanmegne.com` | `app:<proj>` | `<proj>@` *(optional, via catch-all)* |

Any subdomain `from` works because the `kanmegne.com` DKIM signs the whole domain tree; a new project needs
**no new DNS** — just a new `from` string and a `tag`. The catch-all rule means `anything@kanmegne.com`
already reaches Gmail, so a new project's inbound address is free too.

## Consumer contract (what apps read)

Apps consume the shared `../shared-infra/.env` (via `--env-file`). The email vars:

| Var | Meaning |
|---|---|
| `RESEND_API_KEY` | the one shared Resend key (empty in dev → sending is a no-op locally) |
| `EMAIL_FROM` | canonical default envelope `noreply@kanmegne.com` |
| `RESEND_FROM_EMAIL` | **alias of `EMAIL_FROM`** — the var Retrieva's `emailService.ts` actually reads. Keep both set to the same value (zero-churn reconciliation; apps may read either) |
| `RESEND_FROM_NAME` | optional display name (e.g. `Retrieva`) |
| `RESEND_REPLY_TO` | `contact@kanmegne.com` — replies route back to Gmail via Cloudflare |

Inbound needs **no env var** — it's pure DNS/dashboard config on the Cloudflare side.

## One-time setup runbook

Do these once, in order. Prerequisite: `kanmegne.com` is on Cloudflare (nameservers delegated).

### 1. Cloudflare Email Routing (inbound)
1. Cloudflare → `kanmegne.com` → **Email → Email Routing → Get started / Enable**.
2. **Destination address:** add `kanmegnea@gmail.com` → Cloudflare emails a confirmation link → click it.
3. **Routing rules:** add a **catch-all → `kanmegnea@gmail.com`**, plus explicit `contact@`, `admin@`,
   `support@` → same Gmail (explicit rules are nicer in the dashboard list).
4. Cloudflare auto-adds the root **MX** (`route1/2/3.mx.cloudflare.net`) + root **SPF**
   (`include:_spf.mx.cloudflare.net`). Leave them as-is.

### 2. Resend (outbound)
1. Create the **new** Resend account (dashboard — no API to bootstrap the first key).
2. **Add Domain** `kanmegne.com` → set a **custom Return-Path = `send`** (→ `send.kanmegne.com`).
3. Resend shows the records to add: `send` **MX**, `send` **SPF** TXT, `resend._domainkey` **DKIM**,
   `_dmarc` **TXT**. Add each in **Cloudflare DNS** (do **not** add a root MX or root SPF).
4. Click **Verify** → wait for green.
5. Create **one** API key → paste it into `make secrets-edit` (→ `.env.sops`). Later the same key goes into
   `.env.prod.sops` for the box.

### 3. Gmail reply-as (send-as via Resend SMTP)
1. Gmail → **Settings → Accounts and Import → Send mail as → Add another email address**.
2. Address `contact@kanmegne.com`, uncheck "treat as alias" if you want it as a true identity.
3. **SMTP:** server `smtp.resend.com`, port **587** (TLS), username `resend`, password = a Resend API key.
4. Gmail emails a verification code to `contact@kanmegne.com` → Cloudflare Routing delivers it to your
   Gmail → enter the code. Repeat per address you want to reply as (`support@`, etc.).

## Verification

```bash
dig +short MX  kanmegne.com                 # → route{1,2,3}.mx.cloudflare.net (inbound)
dig +short TXT kanmegne.com | grep spf      # → exactly ONE v=spf1 ..._spf.mx.cloudflare.net
dig +short MX  send.kanmegne.com            # → Resend/SES return-path
dig +short TXT resend._domainkey.kanmegne.com   # → DKIM present
```

- Resend dashboard: domain **Verified**.
- **Outbound:** send via the Resend API `from: noreply@kanmegne.com` → it arrives, and the headers / a
  tool like mail-tester show **DKIM pass · SPF pass · DMARC pass**.
- **Inbound:** send from an external account to `contact@kanmegne.com` → lands in Gmail.
- **Reply-as:** reply in Gmail → the recipient sees `contact@kanmegne.com` as the sender.

## Rollout (additive)

1. Stand up inbound (Routing) + outbound (Resend) on `kanmegne.com` per the runbook.
2. Point consumers at the new `from` (`.env` + Retrieva `RESEND_FROM_EMAIL=noreply@retrieva.kanmegne.com`).
3. In **prod** the same records are declared in `terraform/cloudflare.tf` (Email Routing rules + Resend
   verification records) so the box inherits the capability — see
   [Production (VPS)](production.md).
4. Once mail is verified on `kanmegne.com`, retire `devandre.sbs` / `retrieva.online` (auto-renew off).

## App outbound wiring (prod box — done 2026-12-11)

Both prod apps send transactional mail through **Resend SMTP** (`smtp.resend.com:465` SSL, user `resend`,
password `RESEND_SMTP_KEY`, from `EMAIL_FROM` = `noreply@kanmegne.com`). Verified end-to-end — each
delivered a test to the owner's Gmail.

| App | How it's wired | Reproduce |
|---|---|---|
| **Authentik** | `AUTHENTIK_EMAIL__*` env on the shared `authentik-env` anchor (`docker-compose.yml`) — read at container start | in git; recreate authentik (`make prod-up`) |
| **Odoo** | an `ir.mail_server` record "Resend" + `mail.default.from` / `mail.catchall.domain` params (runtime DB config) | `docker exec shared-odoo odoo shell` → create `ir.mail_server` (host `smtp.resend.com`, port 465, ssl, user `resend`, pass `$RESEND_SMTP_KEY`, `from_filter=kanmegne.com`) |

Test: Authentik → `django.core.mail.send_mail(...)` in `ak shell`; Odoo → `ir.mail_server.test_smtp_connection()` + a `mail.mail` send. An empty `RESEND_SMTP_KEY` (e.g. dev) just disables sending — no breakage.

See [Services](services.md), [Secrets & Vaultwarden](secrets.md), and [Production (VPS)](production.md).
