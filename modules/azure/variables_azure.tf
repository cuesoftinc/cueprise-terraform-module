variable "dns_confirmed" {
  description = "Set true on the second apply, once the CNAME and asuid TXT records from dns_records exist: binds the custom domains and managed certificates."
  type        = bool
  default     = false
}
