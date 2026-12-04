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
