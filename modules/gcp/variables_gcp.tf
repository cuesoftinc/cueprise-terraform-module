variable "project_id" {
  description = "Google Cloud project that receives the deployment."
  type        = string
}

variable "engine_max_instances" {
  description = "Maximum Cloud Run instances of the engine. Keep instances x pool size below the database's max_connections."
  type        = number
  default     = 3
}
