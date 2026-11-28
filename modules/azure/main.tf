data "azurerm_client_config" "current" {}

resource "random_string" "suffix" {
  length  = 6
  special = false
  upper   = false
}

locals {
  location     = coalesce(var.region, "eastus")
  api_host     = "${var.api_subdomain}.${var.domain}"
  console_host = "${var.console_subdomain}.${var.domain}"
  api_url      = "https://${local.api_host}"
  console_url  = "https://${local.console_host}"
  jobs         = jsondecode(file("${path.module}/jobs.json"))
  suffix       = random_string.suffix.result
  storage_name = "${substr(replace(var.name, "-", ""), 0, 16)}${local.suffix}"
  vault_name   = "kv-${substr(var.name, 0, 12)}-${local.suffix}"
  pool_max     = 15

  pg_sku    = { small = "B_Standard_B1ms", medium = "GP_Standard_D2ds_v5", large = "GP_Standard_D4ds_v5" }[var.postgres_size]
  redis_sku = { small = "Balanced_B0", medium = "Balanced_B3", large = "Balanced_B5" }[var.postgres_size]
  api_min   = var.postgres_size == "small" ? 1 : 2

  generated_secret_names = ["DATABASE_URL", "JWT_SECRET", "SESSION_SECRET", "REDIS_PASSWORD", "LICENSE_KEY", "SCHEDULER_SHARED_SECRET"]
  datadog_secret_names   = var.datadog_enabled ? ["DD_API_KEY"] : []
  secret_names           = toset(concat(local.generated_secret_names, local.datadog_secret_names, nonsensitive(keys(var.partner_secrets))))
  secret_ref             = { for k in local.secret_names : k => lower(replace(k, "_", "-")) }

  secret_values = merge(
    var.partner_secrets,
    var.datadog_enabled ? { DD_API_KEY = var.datadog_api_key } : {},
    {
      DATABASE_URL            = "postgres://${local.pg_admin}:${random_password.db.result}@${azurerm_postgresql_flexible_server.main.fqdn}:5432/${local.pg_admin}?sslmode=require"
      JWT_SECRET              = random_password.jwt.result
      SESSION_SECRET          = random_password.session.result
      REDIS_PASSWORD          = azurerm_managed_redis.main.default_database[0].primary_access_key
      LICENSE_KEY             = var.license_key
      SCHEDULER_SHARED_SECRET = random_password.scheduler.result
    },
  )
  pg_admin = "cueprise"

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
      PORT                       = "8080"
      APP_NAME                   = "Cueprise"
      COMPANY_NAME               = var.company_name
      COMPANY_COUNTRY_CODE       = var.company_country_code
      SUPER_ADMIN_EMAIL          = var.super_admin_email
      DATABASE_POOL_MAX          = tostring(local.pool_max)
      REDIS_HOST                 = azurerm_managed_redis.main.hostname
      REDIS_PORT                 = "10000"
      REDIS_TLS                  = "true"
      LOCAL_SINGLE_INSTANCE_MODE = "false"
      CACHE_TENANT               = var.name
      TRUST_PROXY_HEADERS        = "true"
      TRUSTED_PROXY_HOPS         = "1"
      WEB_URL                    = local.console_url
      PUBLIC_URL                 = local.api_url
      CORS_ORIGINS               = local.console_url
      GOOGLE_REDIRECT_URI        = "${local.api_url}/v1/auth/sso/google/callback"
      STORAGE_DRIVER             = "azblob"
      STORAGE_BUCKET             = azurerm_storage_container.files.name
      STORAGE_AZURE_ACCOUNT      = azurerm_storage_account.files.name
      AZURE_CLIENT_ID            = azurerm_user_assigned_identity.apps["api"].client_id
      SCHEDULER_AUTH_MODE        = "shared-secret"
      RENDER_DISPATCH            = "pull"
      RENDER_ENGINE_URL          = local.api_url
      PLAY_INTEGRITY_MODE        = "off"
      LICENSING_API_URL          = var.licensing_api_url
      LICENSE_OFFLINE_GRACE_DAYS = tostring(var.license_offline_grace_days)
    },
  )

  engine_image = "${var.engine_image}:${var.image_tag}"

  worker_keys         = ["APP_ENV", "DATABASE_POOL_MAX", "STORAGE_DRIVER", "STORAGE_BUCKET", "STORAGE_AZURE_ACCOUNT", "AZURE_CLIENT_ID", "RENDER_ENGINE_URL"]
  worker_plain        = merge({ for k in local.worker_keys : k => local.engine_plain[k] }, { AZURE_CLIENT_ID = azurerm_user_assigned_identity.apps["render"].client_id })
  worker_secret_names = toset(["DATABASE_URL", "SCHEDULER_SHARED_SECRET"])
}

resource "azurerm_resource_group" "main" {
  name     = var.name
  location = local.location
}

# Network: the Container Apps environment, the database and the private endpoints share one virtual network.
resource "azurerm_virtual_network" "main" {
  name                = var.name
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  address_space       = ["10.40.0.0/16"]
}

resource "azurerm_subnet" "apps" {
  name                 = "apps"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.40.0.0/23"]

  delegation {
    name = "apps"
    service_delegation {
      name    = "Microsoft.App/environments"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_subnet" "db" {
  name                 = "db"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.40.2.0/28"]

  delegation {
    name = "postgres"
    service_delegation {
      name    = "Microsoft.DBforPostgreSQL/flexibleServers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_subnet" "endpoints" {
  name                 = "endpoints"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.40.3.0/28"]
}

resource "azurerm_private_dns_zone" "postgres" {
  name                = "${var.name}.postgres.database.azure.com"
  resource_group_name = azurerm_resource_group.main.name
}

resource "azurerm_private_dns_zone_virtual_network_link" "postgres" {
  name                  = "postgres"
  resource_group_name   = azurerm_resource_group.main.name
  private_dns_zone_name = azurerm_private_dns_zone.postgres.name
  virtual_network_id    = azurerm_virtual_network.main.id
}

resource "azurerm_private_dns_zone" "redis" {
  name                = "privatelink.redis.azure.net"
  resource_group_name = azurerm_resource_group.main.name
}

resource "azurerm_private_dns_zone_virtual_network_link" "redis" {
  name                  = "redis"
  resource_group_name   = azurerm_resource_group.main.name
  private_dns_zone_name = azurerm_private_dns_zone.redis.name
  virtual_network_id    = azurerm_virtual_network.main.id
}

resource "azurerm_private_endpoint" "redis" {
  name                = "${var.name}-redis"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  subnet_id           = azurerm_subnet.endpoints.id

  private_service_connection {
    name                           = "redis"
    private_connection_resource_id = azurerm_managed_redis.main.id
    subresource_names              = ["redisEnterprise"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "redis"
    private_dns_zone_ids = [azurerm_private_dns_zone.redis.id]
  }
}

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

resource "random_password" "scheduler" {
  length  = 48
  special = false
}

# Data plane: Postgres and Redis have no public endpoint; they answer inside the virtual network only.
resource "azurerm_postgresql_flexible_server" "main" {
  name                          = "${var.name}-${local.suffix}"
  resource_group_name           = azurerm_resource_group.main.name
  location                      = azurerm_resource_group.main.location
  version                       = "16"
  sku_name                      = local.pg_sku
  storage_mb                    = 32768
  administrator_login           = local.pg_admin
  administrator_password        = random_password.db.result
  backup_retention_days         = 7
  public_network_access_enabled = false
  delegated_subnet_id           = azurerm_subnet.db.id
  private_dns_zone_id           = azurerm_private_dns_zone.postgres.id

  depends_on = [azurerm_private_dns_zone_virtual_network_link.postgres]

  lifecycle {
    ignore_changes = [zone, high_availability[0].standby_availability_zone]
  }
}

resource "azurerm_postgresql_flexible_server_database" "main" {
  name      = local.pg_admin
  server_id = azurerm_postgresql_flexible_server.main.id
}

resource "azurerm_managed_redis" "main" {
  name                = "${var.name}-${local.suffix}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  sku_name            = local.redis_sku

  public_network_access = "Disabled"

  default_database {
    access_keys_authentication_enabled = true
    client_protocol                    = "Encrypted"
    clustering_policy                  = "EnterpriseCluster"
  }
}

# Storage: private by default; public_product_images opens the whole container because the engine's azblob driver uses one container. Shared keys are off.
resource "azurerm_storage_account" "files" {
  name                            = local.storage_name
  resource_group_name             = azurerm_resource_group.main.name
  location                        = azurerm_resource_group.main.location
  account_tier                    = "Standard"
  account_replication_type        = "ZRS"
  allow_nested_items_to_be_public = var.public_product_images
  min_tls_version                 = "TLS1_2"
  shared_access_key_enabled       = false
}

resource "azurerm_storage_container" "files" {
  name                  = "files"
  storage_account_id    = azurerm_storage_account.files.id
  container_access_type = var.public_product_images ? "blob" : "private"
}

# Identity and secrets: one identity per workload; only the engine reads every secret.
locals {
  identities = {
    api    = { vault_wide = true, secrets = [], storage = true }
    render = { vault_wide = false, secrets = ["DATABASE_URL", "SCHEDULER_SHARED_SECRET"], storage = true }
    jobs   = { vault_wide = false, secrets = ["SCHEDULER_SHARED_SECRET"], storage = false }
  }
  secret_grants = merge([
    for id, v in local.identities : { for k in v.secrets : "${id}/${k}" => { identity = id, secret = k } }
  ]...)
}

resource "azurerm_user_assigned_identity" "apps" {
  for_each            = local.identities
  name                = "${var.name}-${each.key}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
}

resource "azurerm_role_assignment" "storage" {
  for_each             = { for k, v in local.identities : k => v if v.storage }
  scope                = azurerm_storage_account.files.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_user_assigned_identity.apps[each.key].principal_id
}

resource "azurerm_key_vault" "main" {
  name                       = local.vault_name
  resource_group_name        = azurerm_resource_group.main.name
  location                   = azurerm_resource_group.main.location
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  purge_protection_enabled   = true
}

resource "azurerm_role_assignment" "vault_reader" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.apps["api"].principal_id
}

resource "azurerm_role_assignment" "secret_reader" {
  for_each             = local.secret_grants
  scope                = azurerm_key_vault_secret.s[each.value.secret].resource_manager_id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.apps[each.value.identity].principal_id
}

resource "azurerm_role_assignment" "vault_writer" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_key_vault_secret" "s" {
  for_each     = local.secret_names
  name         = local.secret_ref[each.key]
  key_vault_id = azurerm_key_vault.main.id
  value        = local.secret_values[each.key]

  depends_on = [azurerm_role_assignment.vault_writer]
}

# Compute: Container Apps for the engine, the console and the pull render worker.
resource "azurerm_log_analytics_workspace" "main" {
  name                = var.name
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  sku                 = "PerGB2018"
  retention_in_days   = 30
}

resource "azurerm_container_app_environment" "main" {
  name                       = var.name
  resource_group_name        = azurerm_resource_group.main.name
  location                   = azurerm_resource_group.main.location
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id
  infrastructure_subnet_id   = azurerm_subnet.apps.id

  workload_profile {
    name                  = "Consumption"
    workload_profile_type = "Consumption"
  }
}

resource "azurerm_container_app" "api" {
  name                         = "${var.name}-api"
  resource_group_name          = azurerm_resource_group.main.name
  container_app_environment_id = azurerm_container_app_environment.main.id
  revision_mode                = "Single"

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.apps["api"].id]
  }

  dynamic "secret" {
    for_each = local.secret_names
    content {
      name                = local.secret_ref[secret.key]
      key_vault_secret_id = azurerm_key_vault_secret.s[secret.key].versionless_id
      identity            = azurerm_user_assigned_identity.apps["api"].id
    }
  }

  ingress {
    external_enabled = true
    target_port      = 8080

    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    min_replicas = local.api_min
    max_replicas = 3

    container {
      name   = "api"
      image  = local.engine_image
      cpu    = 1
      memory = "2Gi"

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
          name        = env.key
          secret_name = local.secret_ref[env.key]
        }
      }

      startup_probe {
        transport               = "HTTP"
        path                    = "/ready"
        port                    = 8080
        interval_seconds        = 10
        failure_count_threshold = 24
      }
    }
  }

  depends_on = [azurerm_role_assignment.vault_reader]
}

resource "azurerm_container_app" "console" {
  name                         = "${var.name}-console"
  resource_group_name          = azurerm_resource_group.main.name
  container_app_environment_id = azurerm_container_app_environment.main.id
  revision_mode                = "Single"

  ingress {
    external_enabled = true
    target_port      = 8080

    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    min_replicas = 1
    max_replicas = 3

    container {
      name   = "console"
      image  = "${var.console_image}:${var.console_image_tag}"
      cpu    = 0.5
      memory = "1Gi"

      env {
        name  = "NEXT_PUBLIC_API_URL"
        value = "${local.api_url}/v1"
      }
    }
  }
}

resource "azurerm_container_app" "render" {
  name                         = "${var.name}-render"
  resource_group_name          = azurerm_resource_group.main.name
  container_app_environment_id = azurerm_container_app_environment.main.id
  revision_mode                = "Single"

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.apps["render"].id]
  }

  dynamic "secret" {
    for_each = local.worker_secret_names
    content {
      name                = local.secret_ref[secret.key]
      key_vault_secret_id = azurerm_key_vault_secret.s[secret.key].versionless_id
      identity            = azurerm_user_assigned_identity.apps["render"].id
    }
  }

  template {
    min_replicas = 1
    max_replicas = 1

    container {
      name    = "render"
      image   = local.engine_image
      command = ["/usr/local/bin/render-media"]
      args    = ["worker"]
      cpu     = 4
      memory  = "8Gi"

      dynamic "env" {
        for_each = local.worker_plain
        content {
          name  = env.key
          value = env.value
        }
      }

      dynamic "env" {
        for_each = local.worker_secret_names
        content {
          name        = env.key
          secret_name = local.secret_ref[env.key]
        }
      }
    }
  }

  depends_on = [azurerm_role_assignment.secret_reader]
}

# Scheduled jobs: Azure has no HTTP cron, so each job is a Container Apps Job that runs curl on the cron schedule (UTC).
resource "azurerm_container_app_job" "job" {
  for_each                     = { for j in local.jobs : j.name => j }
  name                         = "${substr(var.name, 0, 8)}-${substr(each.key, 0, 19)}"
  resource_group_name          = azurerm_resource_group.main.name
  location                     = azurerm_resource_group.main.location
  container_app_environment_id = azurerm_container_app_environment.main.id
  replica_timeout_in_seconds   = each.value.timeout
  replica_retry_limit          = 0

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.apps["jobs"].id]
  }

  secret {
    name                = "scheduler-shared-secret"
    key_vault_secret_id = azurerm_key_vault_secret.s["SCHEDULER_SHARED_SECRET"].versionless_id
    identity            = azurerm_user_assigned_identity.apps["jobs"].id
  }

  schedule_trigger_config {
    cron_expression          = each.value.schedule
    parallelism              = 1
    replica_completion_count = 1
  }

  template {
    container {
      name    = "call"
      image   = "docker.io/curlimages/curl:8.11.1"
      command = ["sh", "-c"]
      args    = ["curl -fsS -m ${each.value.timeout} -X POST -H \"Authorization: Bearer $SCHEDULER_SHARED_SECRET\" ${local.api_url}/internal/jobs/${each.key} >/dev/null"]
      cpu     = 0.25
      memory  = "0.5Gi"

      env {
        name        = "SCHEDULER_SHARED_SECRET"
        secret_name = "scheduler-shared-secret"
      }
    }
  }

  depends_on = [azurerm_role_assignment.secret_reader]
}

# Custom domains: bound on the second apply, after the partner created the CNAME and asuid TXT records.
resource "azurerm_container_app_environment_managed_certificate" "host" {
  for_each                     = var.dns_confirmed ? local.hosts : {}
  name                         = "${var.name}-${each.key}"
  container_app_environment_id = azurerm_container_app_environment.main.id
  subject_name                 = each.value.host

  depends_on = [azurerm_container_app.api, azurerm_container_app.console]
}

locals {
  hosts = {
    api     = { host = local.api_host, app = azurerm_container_app.api }
    console = { host = local.console_host, app = azurerm_container_app.console }
  }
}

resource "azurerm_container_app_custom_domain" "host" {
  for_each                                 = var.dns_confirmed ? local.hosts : {}
  name                                     = each.value.host
  container_app_id                         = each.value.app.id
  container_app_environment_certificate_id = azurerm_container_app_environment_managed_certificate.host[each.key].id
  certificate_binding_type                 = "SniEnabled"
}

check "azure_ignores" {
  assert {
    condition     = !var.static_egress
    error_message = "static_egress is not supported by the azure module yet: Container Apps outbound addresses are not fixed."
  }
}
