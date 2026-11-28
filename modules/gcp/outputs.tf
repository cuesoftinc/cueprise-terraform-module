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
    for m in [google_cloud_run_domain_mapping.api, google_cloud_run_domain_mapping.console] : [
      for r in m.status[0].resource_records : {
        name  = m.name
        type  = r.type
        value = r.rrdata
      }
    ]
  ])
}

output "secret_refs" {
  description = "Where each secret lives in the partner's secret store: names and references, never values."
  value       = { for k, s in google_secret_manager_secret.s : k => s.id }
}

output "db_endpoint" {
  description = "Postgres endpoint (host and port)."
  value       = "${google_sql_database_instance.main.private_ip_address}:5432"
}

output "egress_ip" {
  description = "Fixed outbound IP when static_egress is true, else null."
  value       = var.static_egress ? google_compute_address.egress[0].address : null
}
