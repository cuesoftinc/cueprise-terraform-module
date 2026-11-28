variable "dns_confirmed" {
  description = "Set true on the second apply, once the certificate validation record exists in DNS: switches the load balancer to HTTPS."
  type        = bool
  default     = false
}
