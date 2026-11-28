locals {
  api_host     = "${var.api_subdomain}.${var.domain}"
  console_host = "${var.console_subdomain}.${var.domain}"
  files_host   = "${var.files_subdomain}.${var.domain}"
  api_url      = "https://${local.api_host}"
  console_url  = "https://${local.console_host}"
  bucket       = "${var.name}-files"
  pool_max     = { small = 10, medium = 25, large = 50 }[var.postgres_size]
  jobs         = jsondecode(file("${path.module}/jobs.json"))

  engine_image  = "${var.engine_image}:${var.image_tag}"
  console_image = "${var.console_image}:${var.console_image_tag}"

  generated_secrets = {
    JWT_SECRET              = random_password.jwt.result
    SESSION_SECRET          = random_password.session.result
    SCHEDULER_SHARED_SECRET = random_password.scheduler.result
    REDIS_PASSWORD          = random_password.redis.result
    LICENSE_KEY             = var.license_key
  }

  engine_plain = {
    APP_ENV                    = var.environment
    PORT                       = "8080"
    APP_NAME                   = "Cueprise"
    COMPANY_NAME               = var.company_name
    COMPANY_COUNTRY_CODE       = var.company_country_code
    SUPER_ADMIN_EMAIL          = var.super_admin_email
    DATABASE_URL               = "postgres://${var.name}:${random_password.postgres.result}@postgres:5432/${var.name}?sslmode=disable"
    DATABASE_POOL_MAX          = tostring(local.pool_max)
    REDIS_HOST                 = "valkey"
    REDIS_PORT                 = "6379"
    REDIS_TLS                  = "false"
    LOCAL_SINGLE_INSTANCE_MODE = "false"
    CACHE_TENANT               = var.name
    TRUST_PROXY_HEADERS        = "true"
    TRUSTED_PROXY_HOPS         = "1"
    WEB_URL                    = local.console_url
    PUBLIC_URL                 = local.api_url
    CORS_ORIGINS               = local.console_url
    GOOGLE_REDIRECT_URI        = "${local.api_url}/v1/auth/sso/google/callback"
    STORAGE_DRIVER             = "s3"
    STORAGE_BUCKET             = local.bucket
    STORAGE_S3_ENDPOINT        = "http://minio:9000"
    STORAGE_S3_REGION          = "us-east-1"
    STORAGE_S3_PATH_STYLE      = "true"
    STORAGE_S3_ACCESS_KEY_ID   = random_string.minio_user.result
    STORAGE_PUBLIC_URL_BASE    = "https://${local.files_host}/${local.bucket}"
    SCHEDULER_AUTH_MODE        = "shared-secret"
    RENDER_DISPATCH            = "pull"
    PLAY_INTEGRITY_MODE        = "off"
    LICENSING_API_URL          = var.licensing_api_url
    LICENSE_OFFLINE_GRACE_DAYS = tostring(var.license_offline_grace_days)
  }

  datadog_env = var.datadog_enabled ? {
    DD_SITE    = var.datadog_site
    DD_SERVICE = var.name
    DD_ENV     = var.environment
    DD_VERSION = var.image_tag
  } : {}

  datadog_secret_env = var.datadog_enabled ? { DD_API_KEY = var.datadog_api_key } : {}

  all_secret_env = merge(
    var.partner_secrets,
    local.datadog_secret_env,
    local.generated_secrets,
    { STORAGE_S3_SECRET_ACCESS_KEY = random_password.minio.result },
  )

  engine_env = merge(var.partner_config, local.engine_plain, local.datadog_env)

  infra_env = {
    POSTGRES_USER       = var.name
    POSTGRES_DB         = var.name
    POSTGRES_PASSWORD   = random_password.postgres.result
    REDIS_PASSWORD      = random_password.redis.result
    MINIO_ROOT_USER     = random_string.minio_user.result
    MINIO_ROOT_PASSWORD = random_password.minio.result
  }

  engine_all      = merge(local.engine_env, local.all_secret_env)
  engine_env_text = join("\n", [for k in sort(keys(local.engine_all)) : "${k}='${local.engine_all[k]}'"])
  infra_env_text  = join("\n", [for k in sort(keys(local.infra_env)) : "${k}='${local.infra_env[k]}'"])

  worker_keys = ["APP_ENV", "DATABASE_URL", "DATABASE_POOL_MAX", "STORAGE_DRIVER", "STORAGE_BUCKET", "STORAGE_S3_ENDPOINT", "STORAGE_S3_REGION", "STORAGE_S3_PATH_STYLE", "STORAGE_S3_ACCESS_KEY_ID", "STORAGE_S3_SECRET_ACCESS_KEY", "STORAGE_PUBLIC_URL_BASE", "SCHEDULER_SHARED_SECRET"]
  worker_all  = merge({ for k in local.worker_keys : k => local.engine_all[k] }, { RENDER_ENGINE_URL = "http://engine:8080" })
  worker_text = join("\n", [for k in sort(keys(local.worker_all)) : "${k}='${local.worker_all[k]}'"])

  compose = {
    name = var.name
    services = {
      postgres = {
        image       = "postgres:16-alpine"
        restart     = "unless-stopped"
        env_file    = ["infra.env"]
        volumes     = ["pgdata:/var/lib/postgresql/data"]
        healthcheck = { test = ["CMD-SHELL", "pg_isready -U ${var.name}"], interval = "5s", timeout = "3s", retries = 10 }
      }
      valkey = {
        image       = "valkey/valkey:8-alpine"
        restart     = "unless-stopped"
        env_file    = ["infra.env"]
        command     = ["sh", "-c", "exec valkey-server --requirepass \"$$REDIS_PASSWORD\" --appendonly yes"]
        volumes     = ["valkeydata:/data"]
        healthcheck = { test = ["CMD-SHELL", "valkey-cli -a \"$$REDIS_PASSWORD\" ping 2>/dev/null | grep -q PONG"], interval = "5s", timeout = "3s", retries = 10 }
      }
      minio = {
        image       = var.minio_image
        restart     = "unless-stopped"
        env_file    = ["infra.env"]
        command     = ["server", "/data"]
        volumes     = ["miniodata:/data"]
        healthcheck = { test = ["CMD", "mc", "ready", "local"], interval = "5s", timeout = "3s", retries = 10 }
      }
      minio-init = {
        image      = var.minio_mc_image
        restart    = "no"
        env_file   = ["infra.env"]
        entrypoint = ["sh", "-c"]
        command    = ["mc alias set local http://minio:9000 \"$$MINIO_ROOT_USER\" \"$$MINIO_ROOT_PASSWORD\" && mc mb -p local/${local.bucket} && mc anonymous set download local/${local.bucket}/products"]
        depends_on = { minio = { condition = "service_healthy" } }
      }
      engine = {
        image    = local.engine_image
        restart  = "unless-stopped"
        env_file = ["engine.env"]
        depends_on = {
          postgres   = { condition = "service_healthy" }
          valkey     = { condition = "service_healthy" }
          minio-init = { condition = "service_completed_successfully" }
        }
      }
      render = {
        image      = local.engine_image
        restart    = "unless-stopped"
        entrypoint = ["/usr/local/bin/render-media"]
        command    = ["worker"]
        env_file   = ["worker.env"]
        depends_on = { engine = { condition = "service_started" } }
      }
      console = {
        image   = local.console_image
        restart = "unless-stopped"
        environment = {
          NEXT_PUBLIC_API_URL = "${local.api_url}/v1"
          PORT                = "8080"
          HOSTNAME            = "0.0.0.0"
        }
      }
      cron = {
        image      = "alpine:3.22"
        restart    = "unless-stopped"
        entrypoint = ["sh", "-c", "apk add --no-cache curl >/dev/null && exec crond -f -L /dev/stdout -c /etc/crontabs"]
        volumes    = ["./crontab:/etc/crontabs/root:ro", "./call-job.sh:/usr/local/bin/call-job:ro"]
        secrets    = ["scheduler_shared_secret"]
        depends_on = { engine = { condition = "service_started" } }
      }
      caddy = {
        image      = "caddy:2-alpine"
        restart    = "unless-stopped"
        ports      = ["80:80", "443:443", "443:443/udp"]
        volumes    = ["./Caddyfile:/etc/caddy/Caddyfile:ro", "caddydata:/data", "caddyconfig:/config"]
        depends_on = { engine = { condition = "service_started" }, console = { condition = "service_started" } }
      }
    }
    secrets = {
      scheduler_shared_secret = { file = "./secrets/scheduler_shared_secret" }
    }
    volumes = {
      pgdata      = {}
      valkeydata  = {}
      miniodata   = {}
      caddydata   = {}
      caddyconfig = {}
    }
  }

  caddyfile = <<-EOT
    ${var.acme_email != "" ? "{\n  email ${var.acme_email}\n}\n" : ""}
    ${local.api_host} {
      @internal path /internal/*
      handle @internal {
        respond 404
      }
      handle {
        reverse_proxy engine:8080
      }
    }

    ${local.console_host} {
      reverse_proxy console:8080
    }

    ${local.files_host} {
      @public path /${local.bucket}/products/*
      handle @public {
        reverse_proxy minio:9000
      }
      handle {
        respond 404
      }
    }
  EOT

  crontab = join("\n", concat(
    [for j in local.jobs : "${j.schedule} /usr/local/bin/call-job ${j.name} ${j.timeout}"],
    [""],
  ))
}

resource "random_password" "jwt" {
  length  = 48
  special = false
}

resource "random_password" "session" {
  length  = 48
  special = false
}

resource "random_password" "scheduler" {
  length  = 48
  special = false
}

resource "random_password" "postgres" {
  length  = 32
  special = false
}

resource "random_password" "redis" {
  length  = 32
  special = false
}

resource "random_password" "minio" {
  length  = 32
  special = false
}

resource "random_string" "minio_user" {
  length  = 16
  special = false
  upper   = false
}

resource "local_sensitive_file" "engine_env" {
  filename             = "${var.output_dir}/engine.env"
  file_permission      = "0600"
  directory_permission = "0700"
  content              = local.engine_env_text

  lifecycle {
    precondition {
      condition     = nonsensitive(alltrue([for v in values(local.engine_all) : !strcontains(v, "'") && !strcontains(v, "\n")]))
      error_message = "partner_config and partner_secrets values must not contain a single quote or a newline."
    }
  }
}

resource "local_sensitive_file" "worker_env" {
  filename             = "${var.output_dir}/worker.env"
  file_permission      = "0600"
  directory_permission = "0700"
  content              = local.worker_text
}

resource "local_sensitive_file" "infra_env" {
  filename             = "${var.output_dir}/infra.env"
  file_permission      = "0600"
  directory_permission = "0700"
  content              = local.infra_env_text
}

resource "local_sensitive_file" "scheduler_secret" {
  filename             = "${var.output_dir}/secrets/scheduler_shared_secret"
  file_permission      = "0600"
  directory_permission = "0700"
  content              = random_password.scheduler.result
}

resource "local_file" "compose" {
  filename             = "${var.output_dir}/docker-compose.yml"
  file_permission      = "0644"
  directory_permission = "0700"
  content              = yamlencode(local.compose)
}

resource "local_file" "caddyfile" {
  filename             = "${var.output_dir}/Caddyfile"
  file_permission      = "0644"
  directory_permission = "0700"
  content              = local.caddyfile
}

resource "local_file" "crontab" {
  filename             = "${var.output_dir}/crontab"
  file_permission      = "0644"
  directory_permission = "0700"
  content              = local.crontab
}

resource "local_file" "call_job" {
  filename             = "${var.output_dir}/call-job.sh"
  file_permission      = "0755"
  directory_permission = "0700"
  content              = <<-EOT
    #!/bin/sh
    # Calls one engine job with the shared secret: call-job <job> <timeout-seconds>
    exec curl -fsS -m "$2" -X POST \
      -H "Authorization: Bearer $(cat /run/secrets/scheduler_shared_secret)" \
      "http://engine:8080/internal/jobs/$1" >/dev/null
  EOT
}

check "docker_ignores" {
  assert {
    condition     = var.region == null && !var.static_egress
    error_message = "region and static_egress have no effect on the docker module: the host's own address is the egress and there is no region."
  }
}
