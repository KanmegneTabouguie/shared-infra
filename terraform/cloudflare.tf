# =============================================================================
# Email capability for kanmegne.com — see docs/email.md
#   INBOUND  = Cloudflare Email Routing (catch-all + role addresses → Gmail)
#   OUTBOUND = Resend verification records (send.* MX/SPF, DKIM, DMARC)
#
# COEXISTENCE RULE (docs/email.md): the ROOT MX + ROOT SPF are managed by Email
# Routing — do NOT declare them here. Resend is verified on the `send.` return-path
# subdomain so inbound (CF) and outbound (Resend) never fight over the root MX/SPF.
#
# "Author now, apply when the prod box is built." `terraform validate` is the check;
# `apply` needs the scoped token + the destination address verified ONCE in the CF
# dashboard (the Gmail verify-email click cannot be scripted), and the `resend_records`
# filled in from the Resend dashboard. The tunnel/Access/app-DNS part of this file
# (deploy/PLAN.md) arrives with the VPS build — this is only the email block.
# =============================================================================

variable "cloudflare_api_token" {
  type        = string
  sensitive   = true
  description = "Scoped CF token: Zone:Read + DNS:Edit + Email Routing:Edit on kanmegne.com. In terraform.tfvars (gitignored)."
  default     = ""
}

variable "cloudflare_account_id" {
  type        = string
  description = "Cloudflare account ID that owns the kanmegne.com zone."
  default     = ""
}

variable "email_domain" {
  type        = string
  description = "Brand domain for email."
  default     = "kanmegne.com"
}

variable "email_destination" {
  type        = string
  description = "Inbound forward target. Must be verified ONCE in the CF dashboard (the verify-email click is manual)."
  default     = "kanmegnea@gmail.com"
}

variable "email_role_addresses" {
  type        = list(string)
  description = "Explicit role prefixes forwarded to the destination (the catch-all already covers everything; these are nicer in the dashboard list)."
  default     = ["contact", "admin", "support"]
}

variable "resend_records" {
  type = list(object({
    name     = string           # e.g. "send", "resend._domainkey", "_dmarc"
    type     = string           # "MX" | "TXT" | "CNAME"
    value    = string           # exact value copied from the Resend dashboard
    priority = optional(number) # MX only (omit for TXT/CNAME)
  }))
  description = "Resend domain-verification records from the Resend dashboard. Do NOT include a root MX or root SPF (coexistence rule)."
  default     = []
}

data "cloudflare_zone" "kanmegne" {
  name = var.email_domain
}

# --- INBOUND: Cloudflare Email Routing -------------------------------------------------
resource "cloudflare_email_routing_settings" "kanmegne" {
  zone_id = data.cloudflare_zone.kanmegne.id
  enabled = true
}

# The forward destination (Gmail). Verification is a one-time manual email click.
resource "cloudflare_email_routing_address" "destination" {
  account_id = var.cloudflare_account_id
  email      = var.email_destination
}

# Catch-all: anything@kanmegne.com → Gmail (so a new project needs no new rule).
resource "cloudflare_email_routing_catch_all" "kanmegne" {
  zone_id = data.cloudflare_zone.kanmegne.id
  name    = "catch-all -> ${var.email_destination}"
  enabled = true

  matcher {
    type = "all"
  }
  action {
    type  = "forward"
    value = [var.email_destination]
  }

  depends_on = [cloudflare_email_routing_address.destination]
}

# Explicit role addresses (contact@/admin@/support@) → Gmail.
resource "cloudflare_email_routing_rule" "role" {
  for_each = toset(var.email_role_addresses)

  zone_id = data.cloudflare_zone.kanmegne.id
  name    = "${each.value}@ -> ${var.email_destination}"
  enabled = true

  matcher {
    type  = "literal"
    field = "to"
    value = "${each.value}@${var.email_domain}"
  }
  action {
    type  = "forward"
    value = [var.email_destination]
  }

  depends_on = [cloudflare_email_routing_address.destination]
}

# --- OUTBOUND: Resend verification records (values from the Resend dashboard) ----------
resource "cloudflare_record" "resend" {
  for_each = { for r in var.resend_records : "${r.type}:${r.name}" => r }

  zone_id  = data.cloudflare_zone.kanmegne.id
  name     = each.value.name
  type     = each.value.type
  content  = each.value.value
  priority = each.value.priority
  ttl      = 1 # 1 = auto
  proxied  = false
}

# --- Retrieva FRONTEND → Vercel -------------------------------------------------------
# retrieva.kanmegne.com is served by Vercel (NOT the box / NOT the tunnel — see
# deploy/PLAN.md "Hosting placement"). DNS-only (grey cloud): Vercel terminates TLS and
# serves from its edge, so it must NOT be proxied through Cloudflare. The backend API
# (api.retrieva.*) is the proxied tunnel record in cloudflare-tunnel.tf.
# Add the custom domain in the Vercel project; Vercel will confirm this CNAME.
resource "cloudflare_record" "retrieva_frontend_vercel" {
  zone_id = data.cloudflare_zone.kanmegne.id
  name    = "retrieva"
  type    = "CNAME"
  content = "cname.vercel-dns.com"
  ttl     = 1 # 1 = auto
  proxied = false
}
