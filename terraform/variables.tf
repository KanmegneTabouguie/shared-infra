# =============================================================================
# Azure (OpenAI) — existant
# =============================================================================
variable "subscription_id" {
  description = "Azure subscription GUID (dans terraform.tfvars, gitignoré — ne pas commit)"
  type        = string
}

variable "resource_group_name" {
  description = "RG existant qui contient la ressource OpenAI (référencé, non géré)"
  type        = string
  default     = "minicloud-ai"
}

variable "openai_account_name" {
  description = "Nom de la ressource Azure OpenAI (repurposée pour le shared-infra)"
  type        = string
  default     = "minicloud-openai"
}

variable "alert_email" {
  description = "Email pour les alertes de budget"
  type        = string
  default     = "kanmegnea@gmail.com"
}

variable "monthly_budget_eur" {
  description = "Budget mensuel (alerte uniquement — le hard-cap réel est max_budget dans LiteLLM)"
  type        = number
  default     = 5
}

# =============================================================================
# Cloudflare — tunnel + Access + DNS app (en plus de cloudflare.tf email). Token déjà dans cloudflare.tf.
# Cloudflare-only (2026-12-10) : le tunnel couvre aussi l'admin (SSH + Postgres TCP), plus de Tailscale.
# =============================================================================
variable "tunnel_secret" {
  type        = string
  description = "Secret du tunnel Cloudflare (base64 de 32+ octets aléatoires : `openssl rand -base64 32`)."
  sensitive   = true
  default     = ""
}

variable "enable_authentik_idp" {
  type        = bool
  description = "Add the Authentik OIDC IdP to Cloudflare Access (2nd apply, after Authentik is up). Until then Access uses email one-time-PIN."
  default     = false
}

variable "authentik_oidc_client_id" {
  type        = string
  description = "client_id OIDC de l'application Authentik 'Cloudflare Access' (IdP d'Access)."
  default     = ""
}

variable "authentik_oidc_client_secret" {
  type        = string
  description = "client_secret OIDC Authentik pour Access."
  sensitive   = true
  default     = ""
}
