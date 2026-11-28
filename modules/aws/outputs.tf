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
  value = concat(
    [for o in aws_acm_certificate.main.domain_validation_options : {
      name  = trimsuffix(o.resource_record_name, ".")
      type  = o.resource_record_type
      value = trimsuffix(o.resource_record_value, ".")
    }],
    [for h in [local.api_host, local.console_host] : { name = h, type = "CNAME", value = aws_lb.main.dns_name }],
  )
}

output "secret_refs" {
  description = "Where each secret lives in the partner's secret store: names and references, never values."
  value       = { for k, s in aws_secretsmanager_secret.s : k => s.arn }
}

output "db_endpoint" {
  description = "Postgres endpoint (host and port)."
  value       = "${aws_db_instance.main.address}:5432"
}

output "egress_ip" {
  description = "Fixed outbound IP when static_egress is true, else null."
  value       = var.static_egress ? aws_eip.egress[0].public_ip : null
}
