output "api_url" {
  description = "Public HTTPS URL of the Cueprise API."
  value       = local.api_url
}

output "console_url" {
  description = "Public HTTPS URL of the Cueprise console."
  value       = local.console_url
}

output "ready_url" {
  description = "URL an uptime monitor checks: GET returns 200 only when Postgres and Redis are healthy."
  value       = "${local.api_url}/ready"
}

output "dns_records" {
  description = "DNS records the partner creates: a list of objects with name, type and value."
  value = flatten([
    for k, h in local.hosts : [
      { name = h.host, type = "CNAME", value = h.app.ingress[0].fqdn },
      { name = "asuid.${h.host}", type = "TXT", value = azurerm_container_app_environment.main.custom_domain_verification_id },
    ]
  ])
}

output "secret_refs" {
  description = "Where each secret lives in the partner's secret store: names and references, never values."
  value       = { for k, s in azurerm_key_vault_secret.s : k => s.versionless_id }
}

output "db_endpoint" {
  description = "Postgres endpoint (host and port)."
  value       = "${azurerm_postgresql_flexible_server.main.fqdn}:5432"
}
