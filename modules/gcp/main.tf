data "google_project" "this" {
  project_id = var.project_id
}

locals {
  region       = coalesce(var.region, "us-central1")
  api_host     = "${var.api_subdomain}.${var.domain}"
  console_host = "${var.console_subdomain}.${var.domain}"
  api_url      = "https://${local.api_host}"
  console_url  = "https://${local.console_host}"
  jobs         = jsondecode(file("${path.module}/jobs.json"))
  bucket       = "${var.project_id}-${var.name}-files"

  # Cloud Run's own address: stable per project number, so the scheduler audience needs no cycle.
  api_service     = "${var.name}-api"
  console_service = "${var.name}-console"
  render_job      = "${var.name}-render"
  api_run_url     = "https://${local.api_service}-${data.google_project.this.number}.${local.region}.run.app"

  sql_tier   = { small = "db-custom-1-3840", medium = "db-custom-2-7680", large = "db-custom-4-15360" }[var.postgres_size]
  redis_tier = { small = "BASIC", medium = "STANDARD_HA", large = "STANDARD_HA" }[var.postgres_size]
  redis_gb   = { small = 1, medium = 2, large = 5 }[var.postgres_size]
  pool_max   = 15

  apis = [
    "run.googleapis.com",
    "sqladmin.googleapis.com",
    "redis.googleapis.com",
    "secretmanager.googleapis.com",
    "cloudscheduler.googleapis.com",
    "servicenetworking.googleapis.com",
    "compute.googleapis.com",
    "iam.googleapis.com",
  ]

  generated_secret_names = ["DATABASE_URL", "JWT_SECRET", "SESSION_SECRET", "REDIS_PASSWORD", "LICENSE_KEY"]
  datadog_secret_names   = var.datadog_enabled ? ["DD_API_KEY"] : []
  secret_names           = toset(concat(local.generated_secret_names, local.datadog_secret_names, nonsensitive(keys(var.partner_secrets))))

  secret_values = merge(
    var.partner_secrets,
    var.datadog_enabled ? { DD_API_KEY = var.datadog_api_key } : {},
    {
      DATABASE_URL   = "postgres://${var.name}:${random_password.db.result}@${google_sql_database_instance.main.private_ip_address}:5432/${var.name}?sslmode=require"
      JWT_SECRET     = random_password.jwt.result
      SESSION_SECRET = random_password.session.result
      REDIS_PASSWORD = google_redis_instance.main.auth_string
      LICENSE_KEY    = var.license_key
    },
  )

  engine_plain = merge(
    var.partner_config,
    var.datadog_enabled ? {
      DD_SITE    = var.datadog_site
      DD_SERVICE = var.name
      DD_ENV     = var.environment
      DD_VERSION = var.image_tag
    } : {},
    {
      APP_ENV                    = var.environment
      APP_NAME                   = "Cueprise"
      COMPANY_NAME               = var.company_name
      COMPANY_COUNTRY_CODE       = var.company_country_code
      SUPER_ADMIN_EMAIL          = var.super_admin_email
      DATABASE_POOL_MAX          = tostring(local.pool_max)
      REDIS_HOST                 = google_redis_instance.main.host
      REDIS_PORT                 = tostring(google_redis_instance.main.port)
      REDIS_TLS                  = "false"
      LOCAL_SINGLE_INSTANCE_MODE = "false"
      CACHE_TENANT               = var.name
      WEB_URL                    = local.console_url
      PUBLIC_URL                 = local.api_url
      CORS_ORIGINS               = local.console_url
      GOOGLE_REDIRECT_URI        = "${local.api_url}/v1/auth/sso/google/callback"
      STORAGE_DRIVER             = "gcs"
      STORAGE_BUCKET             = google_storage_bucket.files.name
      SCHEDULER_AUTH_MODE        = "google"
      SCHEDULER_INVOKER_EMAIL    = google_service_account.scheduler.email
      SCHEDULER_AUDIENCE         = local.api_run_url
      RENDER_DISPATCH            = "cloudrun"
      MEDIA_RENDER_JOB           = local.render_job
      MEDIA_RENDER_PROJECT       = var.project_id
      MEDIA_RENDER_REGION        = local.region
      PLAY_INTEGRITY_MODE        = "off"
      LICENSING_API_URL          = var.licensing_api_url
      LICENSE_OFFLINE_GRACE_DAYS = tostring(var.license_offline_grace_days)
    },
  )

  vpc_egress = var.static_egress ? "ALL_TRAFFIC" : "PRIVATE_RANGES_ONLY"
}

resource "google_project_service" "api" {
  for_each           = toset(local.apis)
  project            = var.project_id
  service            = each.key
  disable_on_destroy = false
}

# Network: Cloud Run reaches Cloud SQL and Memorystore on private addresses.
resource "google_compute_network" "main" {
  project                 = var.project_id
  name                    = var.name
  auto_create_subnetworks = false

  depends_on = [google_project_service.api]
}

resource "google_compute_subnetwork" "main" {
  project       = var.project_id
  name          = var.name
  region        = local.region
  network       = google_compute_network.main.id
  ip_cidr_range = "10.20.0.0/24"
}

resource "google_compute_global_address" "private_services" {
  project       = var.project_id
  name          = "${var.name}-private-services"
  purpose       = "VPC_PEERING"
  address_type  = "INTERNAL"
  prefix_length = 20
  network       = google_compute_network.main.id
}

resource "google_service_networking_connection" "private_services" {
  network                 = google_compute_network.main.id
  service                 = "servicenetworking.googleapis.com"
  reserved_peering_ranges = [google_compute_global_address.private_services.name]
}

resource "google_compute_address" "egress" {
  count   = var.static_egress ? 1 : 0
  project = var.project_id
  name    = "${var.name}-egress"
  region  = local.region
}

resource "google_compute_router" "egress" {
  count   = var.static_egress ? 1 : 0
  project = var.project_id
  name    = "${var.name}-egress"
  region  = local.region
  network = google_compute_network.main.id
}

resource "google_compute_router_nat" "egress" {
  count                              = var.static_egress ? 1 : 0
  project                            = var.project_id
  name                               = "${var.name}-egress"
  region                             = local.region
  router                             = google_compute_router.egress[0].name
  nat_ip_allocate_option             = "MANUAL_ONLY"
  nat_ips                            = [google_compute_address.egress[0].self_link]
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"
}

# Data plane: Postgres 16 and Redis.
resource "random_password" "db" {
  length  = 32
  special = false
}

resource "random_password" "jwt" {
  length  = 48
  special = false
}

resource "random_password" "session" {
  length  = 48
  special = false
}

resource "google_sql_database_instance" "main" {
  project          = var.project_id
  name             = var.name
  region           = local.region
  database_version = "POSTGRES_16"

  settings {
    edition           = "ENTERPRISE"
    tier              = local.sql_tier
    availability_type = var.postgres_size == "small" ? "ZONAL" : "REGIONAL"
    disk_autoresize   = true

    ip_configuration {
      ipv4_enabled    = false
      private_network = google_compute_network.main.id
    }

    backup_configuration {
      enabled                        = true
      point_in_time_recovery_enabled = true
    }
  }

  depends_on = [google_service_networking_connection.private_services]
}

resource "google_sql_database" "main" {
  project  = var.project_id
  name     = var.name
  instance = google_sql_database_instance.main.name
}

resource "google_sql_user" "main" {
  project  = var.project_id
  name     = var.name
  instance = google_sql_database_instance.main.name
  password = random_password.db.result
}

resource "google_redis_instance" "main" {
  project            = var.project_id
  name               = var.name
  region             = local.region
  tier               = local.redis_tier
  memory_size_gb     = local.redis_gb
  redis_version      = "REDIS_7_2"
  authorized_network = google_compute_network.main.id
  connect_mode       = "PRIVATE_SERVICE_ACCESS"
  auth_enabled       = true

  # The engine has no setting for Memorystore's private CA, so TLS stays off inside the private network.
  transit_encryption_mode = "DISABLED"

  depends_on = [google_service_networking_connection.private_services]
}

# Storage: products/ is public read, everything else private.
resource "google_storage_bucket" "files" {
  project                     = var.project_id
  name                        = local.bucket
  location                    = local.region
  uniform_bucket_level_access = true
  public_access_prevention    = "inherited"

  soft_delete_policy {
    retention_duration_seconds = 604800
  }

  depends_on = [google_project_service.api]
}

resource "google_storage_bucket_iam_member" "public_products" {
  bucket = google_storage_bucket.files.name
  role   = "roles/storage.objectViewer"
  member = "allUsers"

  condition {
    title      = "products-prefix-only"
    expression = "resource.name.startsWith(\"projects/_/buckets/${google_storage_bucket.files.name}/objects/products/\")"
  }
}

resource "google_storage_bucket_iam_member" "engine" {
  for_each = { engine = google_service_account.engine.email, render = google_service_account.render.email }
  bucket   = google_storage_bucket.files.name
  role     = "roles/storage.objectAdmin"
  member   = "serviceAccount:${each.value}"
}

# Identities.
resource "google_service_account" "engine" {
  project      = var.project_id
  account_id   = "${var.name}-engine"
  display_name = "Cueprise engine"
}

resource "google_service_account" "render" {
  project      = var.project_id
  account_id   = "${var.name}-render"
  display_name = "Cueprise render job"
}

resource "google_service_account" "console" {
  project      = var.project_id
  account_id   = "${var.name}-console"
  display_name = "Cueprise console"
}

resource "google_service_account" "scheduler" {
  project      = var.project_id
  account_id   = "${var.name}-sched"
  display_name = "Cueprise job scheduler"
}

# Secrets live in the project's Secret Manager.
resource "google_secret_manager_secret" "s" {
  for_each  = local.secret_names
  project   = var.project_id
  secret_id = "${var.name}-${lower(replace(each.key, "_", "-"))}"

  replication {
    auto {}
  }

  depends_on = [google_project_service.api]
}

resource "google_secret_manager_secret_version" "s" {
  for_each    = local.secret_names
  secret      = google_secret_manager_secret.s[each.key].id
  secret_data = local.secret_values[each.key]
}

resource "google_secret_manager_secret_iam_member" "engine" {
  for_each  = local.secret_names
  project   = var.project_id
  secret_id = google_secret_manager_secret.s[each.key].secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.engine.email}"
}

resource "google_secret_manager_secret_iam_member" "render" {
  project   = var.project_id
  secret_id = google_secret_manager_secret.s["DATABASE_URL"].secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.render.email}"
}

# Engine API.
resource "google_cloud_run_v2_service" "engine" {
  project              = var.project_id
  name                 = local.api_service
  location             = local.region
  ingress              = "INGRESS_TRAFFIC_ALL"
  invoker_iam_disabled = true

  template {
    service_account                  = google_service_account.engine.email
    timeout                          = "300s"
    max_instance_request_concurrency = 80

    scaling {
      min_instance_count = 0
      max_instance_count = var.engine_max_instances
    }

    vpc_access {
      egress = local.vpc_egress
      network_interfaces {
        network    = google_compute_network.main.id
        subnetwork = google_compute_subnetwork.main.id
      }
    }

    containers {
      image = "${var.engine_image}:${var.image_tag}"

      ports {
        container_port = 8080
      }

      resources {
        limits            = { cpu = "1", memory = "1Gi" }
        cpu_idle          = true
        startup_cpu_boost = true
      }

      dynamic "env" {
        for_each = local.engine_plain
        content {
          name  = env.key
          value = env.value
        }
      }

      dynamic "env" {
        for_each = local.secret_names
        content {
          name = env.key
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.s[env.key].secret_id
              version = "latest"
            }
          }
        }
      }

      startup_probe {
        http_get {
          path = "/ready"
        }
        period_seconds    = 10
        timeout_seconds   = 5
        failure_threshold = 24
      }

      liveness_probe {
        http_get {
          path = "/health"
        }
        period_seconds = 30
      }
    }
  }

  depends_on = [google_secret_manager_secret_version.s, google_sql_database.main, google_sql_user.main]
}

# Console: the published image reads NEXT_PUBLIC_API_URL when the container starts.
resource "google_cloud_run_v2_service" "console" {
  project              = var.project_id
  name                 = local.console_service
  location             = local.region
  ingress              = "INGRESS_TRAFFIC_ALL"
  invoker_iam_disabled = true

  template {
    service_account = google_service_account.console.email

    scaling {
      min_instance_count = 0
      max_instance_count = 3
    }

    containers {
      image = "${var.console_image}:${var.console_image_tag}"

      ports {
        container_port = 8080
      }

      resources {
        limits            = { cpu = "1", memory = "512Mi" }
        cpu_idle          = true
        startup_cpu_boost = true
      }

      env {
        name  = "NEXT_PUBLIC_API_URL"
        value = "${local.api_url}/v1"
      }
    }
  }

  depends_on = [google_project_service.api]
}

# Render job: started by the engine with overrides, one execution per render.
resource "google_cloud_run_v2_job" "render" {
  project  = var.project_id
  name     = local.render_job
  location = local.region

  template {
    template {
      service_account = google_service_account.render.email
      timeout         = "3600s"
      max_retries     = 0

      vpc_access {
        egress = local.vpc_egress
        network_interfaces {
          network    = google_compute_network.main.id
          subnetwork = google_compute_subnetwork.main.id
        }
      }

      containers {
        image   = "${var.engine_image}:${var.image_tag}"
        command = ["/usr/local/bin/render-media"]

        resources {
          limits = { cpu = "4", memory = "8Gi" }
        }

        dynamic "env" {
          for_each = local.engine_plain
          content {
            name  = env.key
            value = env.value
          }
        }

        env {
          name = "DATABASE_URL"
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.s["DATABASE_URL"].secret_id
              version = "latest"
            }
          }
        }
      }
    }
  }

  depends_on = [google_secret_manager_secret_version.s]
}

resource "google_cloud_run_v2_job_iam_member" "engine" {
  for_each = toset(["roles/run.jobsExecutorWithOverrides", "roles/run.viewer"])
  project  = var.project_id
  location = local.region
  name     = google_cloud_run_v2_job.render.name
  role     = each.key
  member   = "serviceAccount:${google_service_account.engine.email}"
}

# Scheduled jobs: Cloud Scheduler posts to the engine with a Google ID token.
resource "google_cloud_scheduler_job" "job" {
  for_each         = { for j in local.jobs : j.name => j }
  project          = var.project_id
  region           = local.region
  name             = "${var.name}-${each.key}"
  schedule         = each.value.schedule
  time_zone        = "Etc/UTC"
  attempt_deadline = "${each.value.timeout}s"

  http_target {
    http_method = "POST"
    uri         = "${local.api_run_url}/internal/jobs/${each.key}"

    oidc_token {
      service_account_email = google_service_account.scheduler.email
      audience              = local.api_run_url
    }
  }

  depends_on = [google_project_service.api]
}

# Custom domains: the partner verifies the domain once, then adds the records printed in dns_records.
resource "google_cloud_run_domain_mapping" "api" {
  project  = var.project_id
  location = local.region
  name     = local.api_host

  metadata {
    namespace = var.project_id
  }

  spec {
    route_name = google_cloud_run_v2_service.engine.name
  }
}

resource "google_cloud_run_domain_mapping" "console" {
  project  = var.project_id
  location = local.region
  name     = local.console_host

  metadata {
    namespace = var.project_id
  }

  spec {
    route_name = google_cloud_run_v2_service.console.name
  }
}
