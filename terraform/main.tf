# =============================================================================
# shared-infra — Azure OpenAI en IaC (ressource partagée du lab, repurposée)
# Modèles consommés via le LiteLLM gateway (alias). Isolation par projet = clés
# LiteLLM + budgets au gateway, PAS une ressource Azure par projet.
#
#   tofu init
#   tofu import azurerm_cognitive_account.openai        <ID-account>
#   tofu import azurerm_cognitive_deployment.chat       <ID-deployment-gpt-4.1-mini>
#   tofu import azurerm_cognitive_deployment.embed      <ID-deployment-text-embedding-3-small>
#   tofu plan      # doit être ~no-op sur les 3 (+ créer le budget)
#   tofu apply
# =============================================================================

# RG existant — RÉFÉRENCÉ (data), pas géré : tofu destroy ne le touchera pas
# (il peut contenir d'autres restes de l'ancienne plateforme).
data "azurerm_resource_group" "ai" {
  name = var.resource_group_name
}

# --- La ressource Azure OpenAI (importée) ---
resource "azurerm_cognitive_account" "openai" {
  name                  = var.openai_account_name
  resource_group_name   = data.azurerm_resource_group.ai.name
  location              = data.azurerm_resource_group.ai.location
  kind                  = "OpenAI"
  sku_name              = "S0"
  custom_subdomain_name = var.openai_account_name

  tags = {
    project    = "shared-infra"
    data_class = "P0-public" # lab local, données synthétiques (repurposée depuis minicloud)
    managed_by = "terraform"
  }
}

# --- Chat : gpt-4.1-mini (déjà déployé — importé) ---
resource "azurerm_cognitive_deployment" "chat" {
  name                 = "gpt-4.1-mini"
  cognitive_account_id = azurerm_cognitive_account.openai.id
  model {
    format  = "OpenAI"
    name    = "gpt-4.1-mini"
    version = "2025-04-14"
  }
  sku {
    name     = "Standard"
    capacity = 10
  }
}

# --- Embeddings : text-embedding-3-small (créé via CLI, maintenant importé → IaC) ---
resource "azurerm_cognitive_deployment" "embed" {
  name                 = "text-embedding-3-small"
  cognitive_account_id = azurerm_cognitive_account.openai.id
  model {
    format  = "OpenAI"
    name    = "text-embedding-3-small"
    version = "1"
  }
  sku {
    name     = "GlobalStandard"
    capacity = 10
  }
}

# --- Garde-fou : budget-alerte sur le RG (le hard-cap réel = max_budget LiteLLM) ---
resource "azurerm_consumption_budget_resource_group" "ai" {
  name              = "shared-infra-ai-budget"
  resource_group_id = data.azurerm_resource_group.ai.id
  amount            = var.monthly_budget_eur
  time_grain        = "Monthly"

  time_period {
    start_date = "2026-11-01T00:00:00Z"
  }

  notification {
    enabled        = true
    threshold      = 80
    operator       = "GreaterThan"
    contact_emails = [var.alert_email]
  }
  notification {
    enabled        = true
    threshold      = 100
    operator       = "GreaterThan"
    contact_emails = [var.alert_email]
  }
}
