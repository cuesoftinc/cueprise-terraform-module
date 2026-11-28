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
  value = [
    for h in [local.api_host, local.console_host, local.files_host] : {
      name  = h
      type  = "A"
      value = var.host_public_ip != "" ? var.host_public_ip : "<public IP of the Docker host>"
    }
  ]
}

output "secret_refs" {
  description = "Where each secret lives in the partner's secret store: names and references, never values."
  value       = { for k in nonsensitive(keys(local.all_secret_env)) : k => "${var.output_dir}/engine.env" }
}

output "db_endpoint" {
  description = "Postgres endpoint (host and port)."
  value       = "postgres:5432 (inside the compose network only)"
}

output "compose_file" {
  description = "Compose file to start with: docker compose -f <file> up -d."
  value       = local_file.compose.filename
}
