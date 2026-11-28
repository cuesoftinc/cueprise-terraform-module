variable "dns_confirmed" {
  description = "Set true on the second apply, once the CNAME and asuid TXT records from dns_records exist: binds the custom domains and managed certificates."
  type        = bool
  default     = false
}

variable "public_product_images" {
  description = "Make the whole storage container readable by anyone so product pictures load. The engine's Azure Blob driver uses one container and cannot publish only products/, so leave this false unless the storefront needs it."
  type        = bool
  default     = false
}
