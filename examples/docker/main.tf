terraform {
  required_version = ">= 1.6.0"
}

variable "domain" {
  type = string
}

variable "image_tag" {
  type = string
}

variable "console_image_tag" {
  type = string
}

variable "license_key" {
  type      = string
  sensitive = true
}

variable "company_name" {
  type = string
}

variable "super_admin_email" {
  type = string
}

variable "host_public_ip" {
  type    = string
  default = ""
}

variable "acme_email" {
  type    = string
  default = ""
}

variable "partner_config" {
  type    = map(string)
  default = {}
}

variable "partner_secrets" {
  type      = map(string)
  default   = {}
  sensitive = true
}

module "cueprise" {
  source = "../../modules/docker"

  domain            = var.domain
  image_tag         = var.image_tag
  console_image_tag = var.console_image_tag
  license_key       = var.license_key
  company_name      = var.company_name
  super_admin_email = var.super_admin_email
  host_public_ip    = var.host_public_ip
  acme_email        = var.acme_email
  partner_config    = var.partner_config
  partner_secrets   = var.partner_secrets
  output_dir        = "${path.root}/deploy"
}

output "api_url" {
  value = module.cueprise.api_url
}

output "console_url" {
  value = module.cueprise.console_url
}

output "ready_url" {
  value = module.cueprise.ready_url
}

output "dns_records" {
  value = module.cueprise.dns_records
}

output "secret_refs" {
  value = module.cueprise.secret_refs
}

output "db_endpoint" {
  value = module.cueprise.db_endpoint
}

output "compose_file" {
  value = module.cueprise.compose_file
}
