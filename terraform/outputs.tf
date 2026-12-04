output "azure_openai_endpoint" {
  description = "AZURE_API_BASE pour shared-infra/.env"
  value       = azurerm_cognitive_account.openai.endpoint
}

output "azure_openai_key" {
  description = "AZURE_API_KEY — récupère sans l'afficher : tofu output -raw azure_openai_key"
  value       = azurerm_cognitive_account.openai.primary_access_key
  sensitive   = true
}

output "chat_deployment" {
  value = azurerm_cognitive_deployment.chat.name
}

output "embed_deployment" {
  value = azurerm_cognitive_deployment.embed.name
}
