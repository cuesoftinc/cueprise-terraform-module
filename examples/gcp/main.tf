terraform {
  required_version = ">= 1.6.0"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 6.30.0, < 8.0.0"
    }
  }

  backend "gcs" {}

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

variable "region" {
  type    = string
  default = null
}

variable "postgres_size" {
  type    = string
  default = "small"
}

variable "static_egress" {
  type    = bool
  default = false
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

variable "project_id" {
  type = string
}

module "cueprise" {
  source = "../../modules/gcp"

  domain            = var.domain
  region            = var.region
  image_tag         = var.image_tag
  console_image_tag = var.console_image_tag
  license_key       = var.license_key
  company_name      = var.company_name
  super_admin_email = var.super_admin_email
  postgres_size     = var.postgres_size
  static_egress     = var.static_egress
  partner_config    = var.partner_config
  partner_secrets   = var.partner_secrets
  project_id        = var.project_id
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

provider "google" {
  project = var.project_id
  region  = coalesce(var.region, "us-central1")
}
