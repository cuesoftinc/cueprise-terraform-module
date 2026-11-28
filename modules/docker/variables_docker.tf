variable "output_dir" {
  description = "Directory the module writes docker-compose.yml, the env files and the Caddyfile to. Holds secrets: keep it private."
  type        = string
  default     = "./deploy"
}

variable "host_public_ip" {
  description = "Public IP of the Docker host, printed in the DNS records. Empty prints a placeholder."
  type        = string
  default     = ""
}

variable "acme_email" {
  description = "Contact email for Let's Encrypt certificates issued by Caddy."
  type        = string
  default     = ""
}

variable "files_subdomain" {
  description = "Subdomain that serves the public products/ prefix of the object store."
  type        = string
  default     = "files"
}

variable "minio_image" {
  description = "MinIO server image."
  type        = string
  default     = "quay.io/minio/minio:RELEASE.2025-09-07T16-13-09Z"
}

variable "minio_mc_image" {
  description = "MinIO client image that creates the bucket and makes products/ public."
  type        = string
  default     = "quay.io/minio/mc:RELEASE.2025-08-13T08-35-41Z"
}
