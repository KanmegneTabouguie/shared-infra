terraform {
  required_version = ">= 1.5" # terraform 1.5.7 (dernière version MPL/libre) OU OpenTofu — compatible
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    # cloudflare — zone DNS + Email Routing (entrant) + vérif Resend (sortant) + le tunnel/Access/DNS
    # app du VPS (cloudflare-tunnel.tf). Un seul provider pour les deux.
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 4.0"
    }
    # (Tailscale retiré 2026-12-10 — Cloudflare-only. Oracle/OCI retiré 2026-12-11 — remplacé par Contabo,
    #  provisionné HORS Terraform ; ce TF ne gère plus que Azure OpenAI + Cloudflare.)
  }
}
# NB — pas de provider AWS ici : Bedrock n'a RIEN à créer en IaC (accès modèles = console-only ;
# l'user IAM shared-infra-bedrock = bootstrap manuel, scopé Bedrock-seulement donc ne peut pas
# se gérer lui-même sans devenir admin, ce qu'on refuse pour une clé runtime). La budget AWS $20
# = action console (2 min, débloque le crédit « Explore AWS »). Voir README §Contrôle des coûts.

# Auth = Azure CLI (az login déjà fait sur le Mac). Pas de service principal, pas de Vault
# (le workflow controller+Vault de minicloud-cloud est parti avec le cluster).
provider "azurerm" {
  features {}
  subscription_id = var.subscription_id
}

# Auth = API token scopé (Zone:Edit + Email Routing:Edit + Cloudflare Tunnel + Access sur kanmegne.com).
# Dans terraform.tfvars (gitigné), jamais commité. Voir docs/email.md + docs/production.md.
provider "cloudflare" {
  api_token = var.cloudflare_api_token
}

