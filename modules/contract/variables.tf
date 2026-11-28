variable "name" {
  description = "Deployment name: lowercase letters, digits and hyphens. Prefixes every resource."
  type        = string
  default     = "cueprise"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}[a-z0-9]$", var.name))
    error_message = "name must be 3 to 22 characters: lowercase letters, digits and hyphens, starting with a letter."
  }
}

variable "environment" {
  description = "Environment label: production or staging. Sets APP_ENV."
  type        = string
  default     = "production"

  validation {
    condition     = contains(["production", "staging"], var.environment)
    error_message = "environment must be production or staging."
  }
}

variable "region" {
  description = "Cloud region. Null uses the module's default region; ignored by the docker module."
  type        = string
  default     = null
}

variable "domain" {
  description = "Partner base domain, for example example.com. The API answers on <api_subdomain>.<domain> and the console on <console_subdomain>.<domain>."
  type        = string

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,}$", var.domain))
    error_message = "domain must be a lowercase DNS name such as example.com."
  }
}

variable "api_subdomain" {
  description = "Subdomain of the Cueprise API."
  type        = string
  default     = "api"
}

variable "console_subdomain" {
  description = "Subdomain of the Cueprise console."
  type        = string
  default     = "app"
}

variable "engine_image" {
  description = "Engine image repository, without a tag. Point it at a partner mirror to avoid Docker Hub pulls."
  type        = string
  default     = "docker.io/cuesoft/cueprise"
}

variable "console_image" {
  description = "Console image repository, without a tag."
  type        = string
  default     = "docker.io/cuesoft/cueprise-client"
}

variable "image_tag" {
  description = "Pinned engine release tag such as v1.2.0. Never latest."
  type        = string

  validation {
    condition     = var.image_tag != "latest" && length(var.image_tag) > 0
    error_message = "image_tag must be a pinned release tag, never latest."
  }
}

variable "console_image_tag" {
  description = "Pinned console image tag (the console publishes latest and sha-<commit> tags). Never latest."
  type        = string

  validation {
    condition     = var.console_image_tag != "latest" && length(var.console_image_tag) > 0
    error_message = "console_image_tag must be a pinned tag such as sha-1a2b3c4, never latest."
  }
}

variable "license_key" {
  description = "Licence key issued by Cuesoft for this deployment (LICENSE_KEY)."
  type        = string
  sensitive   = true
}

variable "licensing_api_url" {
  description = "Licensing authority base URL the engine calls home to (LICENSING_API_URL)."
  type        = string
  default     = "https://api.cuesoft.io/v1/licensing"
}

variable "license_offline_grace_days" {
  description = "Days an unreachable licensing authority keeps the last good licence valid, 0 to 365 (LICENSE_OFFLINE_GRACE_DAYS)."
  type        = number
  default     = 7

  validation {
    condition     = var.license_offline_grace_days >= 0 && var.license_offline_grace_days <= 365
    error_message = "license_offline_grace_days must be between 0 and 365."
  }
}

variable "company_name" {
  description = "Registered company name that seeds the company profile (COMPANY_NAME)."
  type        = string
}

variable "company_country_code" {
  description = "ISO country code that seeds the company profile (COMPANY_COUNTRY_CODE)."
  type        = string
  default     = "NG"
}

variable "super_admin_email" {
  description = "Email of the first Owner, created at first boot (SUPER_ADMIN_EMAIL)."
  type        = string
}

variable "partner_config" {
  description = "Non-secret engine environment the partner owns, for example BREVO_FROM_EMAIL, GOOGLE_CLIENT_ID, WHATSAPP_PHONE_NUMBER_ID, GEMINI_PROXY_URL."
  type        = map(string)
  default     = {}
}

variable "partner_secrets" {
  description = "Secret engine environment the partner owns, for example PAYSTACK_SECRET_KEY, BREVO_API_KEY, GOOGLE_CLIENT_SECRET, GEMINI_PROXY_KEY. Stored in the partner's own cloud secret store."
  type        = map(string)
  default     = {}
  sensitive   = true

  validation {
    condition = alltrue([
      for k in keys(nonsensitive(var.partner_secrets)) : can(regex("^[A-Z][A-Z0-9_]*$", k))
    ])
    error_message = "partner_secrets keys must be upper-case environment variable names."
  }
}

variable "postgres_size" {
  description = "Database and cache tier: small, medium or large. Each module maps it to its own instance classes."
  type        = string
  default     = "small"

  validation {
    condition     = contains(["small", "medium", "large"], var.postgres_size)
    error_message = "postgres_size must be small, medium or large."
  }
}

variable "datadog_enabled" {
  description = "Send traces and logs to Datadog (DD_* environment)."
  type        = bool
  default     = false
}

variable "datadog_api_key" {
  description = "Datadog API key; used only when datadog_enabled is true."
  type        = string
  default     = ""
  sensitive   = true
}

variable "datadog_site" {
  description = "Datadog site (DD_SITE)."
  type        = string
  default     = "datadoghq.com"
}

variable "static_egress" {
  description = "Give outbound traffic a fixed IP, for payment or bank APIs that allowlist a source address. Supported by the gcp and aws modules."
  type        = bool
  default     = false
}
