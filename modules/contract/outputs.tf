output "api_url" {
  description = "Public HTTPS URL of the Cueprise API."
  value       = null
}

output "console_url" {
  description = "Public HTTPS URL of the Cueprise console."
  value       = null
}

output "ready_url" {
  description = "URL an uptime monitor checks: GET returns 200 only when Postgres and Redis are healthy."
  value       = null
}

output "dns_records" {
  description = "DNS records the partner creates: a list of objects with name, type and value."
  value       = null
}

output "secret_refs" {
  description = "Where each secret lives in the partner's secret store: names and references, never values."
  value       = null
}

output "db_endpoint" {
  description = "Postgres endpoint (host and port)."
  value       = null
}
