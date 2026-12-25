# =============================================================================
# Cloudflare Tunnel + Access — the ONLY connectivity provider (Tailscale dropped 2026-12-10).
# cloudflared (on the box) dials OUT to this tunnel → 0 inbound ports in steady state. It serves:
#   - PUBLIC apps  : auth.* / api.retrieva.*  → http://traefik:80   (Authentik is NOT Access-gated)
#   - ADMIN (private, Access-gated SSO)       : ssh.int.* → host sshd ; db.int.* → Postgres TCP (DBeaver)
# The email block lives in cloudflare.tf; this file is the box's ingress + admin edges.
#
# DBeaver → prod Postgres (replaces the old Tailscale direct connection):
#   cloudflared access tcp --hostname db.int.kanmegne.com --url 127.0.0.1:5433
#   → DBeaver connects to 127.0.0.1:5433 (role <proj>_ro), Access-gated (SSO), 0 public port.
# SSH:
#   ssh -o ProxyCommand="cloudflared access ssh --hostname ssh.int.kanmegne.com" ubuntu@ssh.int.kanmegne.com
# =============================================================================

resource "cloudflare_zero_trust_tunnel_cloudflared" "box" {
  account_id = var.cloudflare_account_id
  name       = "shared-infra-prod"
  secret     = var.tunnel_secret
  config_src = "cloudflare" # remotely-managed config (below)
}

resource "cloudflare_zero_trust_tunnel_cloudflared_config" "box" {
  account_id = var.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.box.id

  config {
    # --- public apps (cloudflared reaches Traefik by service name on the Docker network) ---
    ingress_rule {
      hostname = "auth.${var.email_domain}"
      service  = "http://traefik:80"
    }
    # Retrieva backend API — SINGLE-level host (retrieva-api.*) so it's covered by the
    # Cloudflare Universal SSL edge cert `*.kanmegne.com` (a 2-level api.retrieva.* is NOT,
    # → TLS handshake failure without paid ACM).
    ingress_rule {
      hostname = "retrieva-api.${var.email_domain}"
      service  = "http://traefik:80"
    }
    # ktayl-iam backend API (Access Governance tenant) — SINGLE-level host `iam.*` for Universal SSL.
    # Public SPA↔API (frontend on Vercel), NOT Access-gated — it authenticates via its own OIDC/session
    # + CORS allow-list (Cloudflare Access would break the SPA's XHR + the OIDC redirect).
    ingress_rule {
      hostname = "iam.${var.email_domain}"
      service  = "http://traefik:80"
    }
    # IKIP backend API (Industrial Knowledge Intelligence Platform tenant) — SINGLE-level host
    # `ikip.*` for Universal SSL. Public SPA↔API (Next.js frontend on Vercel), NOT Access-gated —
    # it authenticates via its own Entra ID OIDC / app JWT + CORS allow-list (Cloudflare Access
    # would break the SPA's XHR + the OIDC redirect). Route: traefik/dynamic.prod/ikip.yml.
    ingress_rule {
      hostname = "ikip.${var.email_domain}"
      service  = "http://traefik:80"
    }
    # Odoo (HR/ERP) — public but Access-gated (owner-only) + the access-jwt forwardAuth at Traefik.
    ingress_rule {
      hostname = "erp.${var.email_domain}"
      service  = "http://traefik:80"
    }
    # Langfuse (LLM observability self-host; tenant repo langfuse-selfhost) — public but
    # Access-gated (owner-only) + the access-jwt forwardAuth at Traefik. SINGLE-level host
    # `langfuse.*` for Universal SSL. Trace ingestion from on-box producers (LiteLLM/Retrieva)
    # goes DIRECT to langfuse-web:3000 on shared-infra-net, not through this gated public host.
    ingress_rule {
      hostname = "langfuse.${var.email_domain}"
      service  = "http://traefik:80"
    }
    # Langfuse INGESTION — single-level host, NOT Access-gated (the Traefik route scopes it to
    # /api/public and the Langfuse project API key is the auth). Lets off-box SDKs (Mac dev
    # projects, CI) send traces. No cloudflare_zero_trust_access_application for this host — that
    # is deliberate (see traefik/dynamic.prod/langfuse-ingest.yml).
    ingress_rule {
      hostname = "langfuse-ingest.${var.email_domain}"
      service  = "http://traefik:80"
    }
    # --- admin: DBeaver → Postgres over the Docker network (Access-gated) ---
    ingress_rule {
      hostname = "db.int.${var.email_domain}"
      service  = "tcp://postgres:5432"
    }
    # --- admin: SSH to the HOST (cloudflared container reaches it via host-gateway — see the
    #     extra_hosts on cloudflared in docker-compose.prod.yml) ---
    ingress_rule {
      hostname = "ssh.int.${var.email_domain}"
      service  = "ssh://host.docker.internal:22"
    }
    # CI auto-deploy SSH — SINGLE-level host so Universal SSL `*.kanmegne.com` covers the edge TLS
    # (the 2-level ssh.int.* fails the handshake). Same host sshd target; gated by the CI service token.
    ingress_rule {
      hostname = "retrieva-deploy.${var.email_domain}"
      service  = "ssh://host.docker.internal:22"
    }
    # catch-all (required last rule)
    ingress_rule {
      service = "http_status:404"
    }
  }
}

# --- DNS: every tunnel hostname → the tunnel CNAME (proxied) ---
locals {
  tunnel_hostnames = {
    auth            = "auth"
    retrieva_api    = "retrieva-api"
    retrieva_deploy = "retrieva-deploy"
    erp             = "erp"
    iam             = "iam"
    ikip            = "ikip"
    langfuse        = "langfuse"
    langfuse_ingest = "langfuse-ingest"
    admin_db        = "db.int"
    admin_ssh       = "ssh.int"
  }
}

resource "cloudflare_record" "tunnel" {
  for_each = local.tunnel_hostnames
  zone_id  = data.cloudflare_zone.kanmegne.id
  name     = each.value
  type     = "CNAME"
  content  = "${cloudflare_zero_trust_tunnel_cloudflared.box.id}.cfargotunnel.com"
  proxied  = true
  ttl      = 1
}

# --- Access: Authentik as the OIDC IdP ---
# SECOND-APPLY only (var.enable_authentik_idp): Authentik runs ON the box, so its OIDC client can't
# exist until the stack is up. Until then Access uses the built-in email one-time-PIN (works with no
# IdP). After prod-up: create the OIDC app in Authentik, set the creds + enable_authentik_idp=true, re-apply.
resource "cloudflare_zero_trust_access_identity_provider" "authentik" {
  count      = var.enable_authentik_idp ? 1 : 0
  account_id = var.cloudflare_account_id
  name       = "Authentik"
  type       = "oidc"
  config {
    client_id     = var.authentik_oidc_client_id
    client_secret = var.authentik_oidc_client_secret
    auth_url      = "https://auth.${var.email_domain}/application/o/authorize/"
    token_url     = "https://auth.${var.email_domain}/application/o/token/"
    certs_url     = "https://auth.${var.email_domain}/application/o/cloudflare-access/jwks/"
    scopes        = ["openid", "email", "profile"]
  }
}

# --- Access apps gating the ADMIN hostnames (SSH + Postgres), owner-only ---
resource "cloudflare_zero_trust_access_application" "admin_ssh" {
  account_id                = var.cloudflare_account_id
  name                      = "shared-infra admin SSH"
  domain                    = "ssh.int.${var.email_domain}"
  type                      = "ssh"
  session_duration          = "24h"
  allowed_idps              = var.enable_authentik_idp ? [cloudflare_zero_trust_access_identity_provider.authentik[0].id] : []
  auto_redirect_to_identity = false
}

resource "cloudflare_zero_trust_access_application" "admin_db" {
  account_id                = var.cloudflare_account_id
  name                      = "shared-infra admin DB"
  domain                    = "db.int.${var.email_domain}"
  type                      = "self_hosted"
  session_duration          = "24h"
  allowed_idps              = var.enable_authentik_idp ? [cloudflare_zero_trust_access_identity_provider.authentik[0].id] : []
  auto_redirect_to_identity = false
}

resource "cloudflare_zero_trust_access_policy" "admin_ssh_allow" {
  account_id     = var.cloudflare_account_id
  application_id = cloudflare_zero_trust_access_application.admin_ssh.id
  name           = "allow owner (email)"
  precedence     = 1
  decision       = "allow"
  include {
    email = [var.alert_email]
  }
}

resource "cloudflare_zero_trust_access_policy" "admin_db_allow" {
  account_id     = var.cloudflare_account_id
  application_id = cloudflare_zero_trust_access_application.admin_db.id
  name           = "allow owner (email)"
  precedence     = 1
  decision       = "allow"
  include {
    email = [var.alert_email]
  }
}

# --- Access app gating the Odoo HR/ERP app (owner-only), browser-facing via SSO ---
resource "cloudflare_zero_trust_access_application" "odoo_erp" {
  account_id                = var.cloudflare_account_id
  name                      = "shared-infra Odoo (HR/ERP)"
  domain                    = "erp.${var.email_domain}"
  type                      = "self_hosted"
  session_duration          = "24h"
  allowed_idps              = var.enable_authentik_idp ? [cloudflare_zero_trust_access_identity_provider.authentik[0].id] : []
  auto_redirect_to_identity = false
}

resource "cloudflare_zero_trust_access_policy" "odoo_erp_allow" {
  account_id     = var.cloudflare_account_id
  application_id = cloudflare_zero_trust_access_application.odoo_erp.id
  name           = "allow owner (email)"
  precedence     = 1
  decision       = "allow"
  include {
    email = [var.alert_email]
  }
}

output "odoo_erp_app_aud" {
  description = "AUD of the Odoo Access app — add to ACCESS_AUD_TAGS so the access-verifier accepts it."
  value       = cloudflare_zero_trust_access_application.odoo_erp.aud
}

# --- Access app gating the Langfuse self-host UI (owner-only), browser-facing via SSO ---
resource "cloudflare_zero_trust_access_application" "langfuse" {
  account_id                = var.cloudflare_account_id
  name                      = "shared-infra Langfuse (self-host)"
  domain                    = "langfuse.${var.email_domain}"
  type                      = "self_hosted"
  session_duration          = "24h"
  allowed_idps              = var.enable_authentik_idp ? [cloudflare_zero_trust_access_identity_provider.authentik[0].id] : []
  auto_redirect_to_identity = false
}

resource "cloudflare_zero_trust_access_policy" "langfuse_allow" {
  account_id     = var.cloudflare_account_id
  application_id = cloudflare_zero_trust_access_application.langfuse.id
  name           = "allow owner (email)"
  precedence     = 1
  decision       = "allow"
  include {
    email = [var.alert_email]
  }
}

output "langfuse_app_aud" {
  description = "AUD of the Langfuse Access app — add to ACCESS_AUD_TAGS so the access-verifier accepts it."
  value       = cloudflare_zero_trust_access_application.langfuse.aud
}

output "admin_ssh_app_aud" {
  description = "AUD of the admin-SSH Access app (for cloudflared access / CI service tokens)."
  value       = cloudflare_zero_trust_access_application.admin_ssh.aud
}

output "tunnel_token" {
  description = "Token the cloudflared container uses — set CLOUDFLARE_TUNNEL_TOKEN in .env.prod from this."
  value       = cloudflare_zero_trust_tunnel_cloudflared.box.tunnel_token
  sensitive   = true
}

output "tunnel_cname" {
  description = "The tunnel's CNAME target (for reference)."
  value       = "${cloudflare_zero_trust_tunnel_cloudflared.box.id}.cfargotunnel.com"
}

# --- CI auto-deploy: Cloudflare Access service token + non-identity policy on the SSH app ----
# Lets GitHub Actions reach the Access-gated ssh.int route non-interactively: cloudflared access
# ssh reads TUNNEL_SERVICE_TOKEN_ID/SECRET (= these). The box deploy SSH key is the second factor.
resource "cloudflare_zero_trust_access_service_token" "ci_deploy" {
  account_id = var.cloudflare_account_id
  name       = "retrieva-ci-deploy"
}

# Dedicated single-level SSH Access app for CI auto-deploy (retrieva-deploy.kanmegne.com),
# so the service-token grant is NOT on the human admin_ssh app and the edge TLS is covered.
resource "cloudflare_zero_trust_access_application" "ci_deploy_ssh" {
  account_id                = var.cloudflare_account_id
  name                      = "retrieva CI deploy SSH"
  domain                    = "retrieva-deploy.${var.email_domain}"
  type                      = "ssh"
  session_duration          = "1h"
  auto_redirect_to_identity = false
}

resource "cloudflare_zero_trust_access_policy" "ci_deploy_ssh_allow" {
  account_id     = var.cloudflare_account_id
  application_id = cloudflare_zero_trust_access_application.ci_deploy_ssh.id
  name           = "allow CI service token"
  precedence     = 1
  decision       = "non_identity"
  include {
    service_token = [cloudflare_zero_trust_access_service_token.ci_deploy.id]
  }
}

output "ci_deploy_client_id" {
  description = "CF Access service-token Client ID → GitHub secret CF_ACCESS_CLIENT_ID."
  value       = cloudflare_zero_trust_access_service_token.ci_deploy.client_id
}

output "ci_deploy_client_secret" {
  description = "CF Access service-token Client Secret → GitHub secret CF_ACCESS_CLIENT_SECRET."
  value       = cloudflare_zero_trust_access_service_token.ci_deploy.client_secret
  sensitive   = true
}
