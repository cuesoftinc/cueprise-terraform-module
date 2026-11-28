data "aws_caller_identity" "this" {}

data "aws_availability_zones" "this" {
  state = "available"
}

locals {
  region       = coalesce(var.region, "us-east-1")
  azs          = slice(data.aws_availability_zones.this.names, 0, 2)
  api_host     = "${var.api_subdomain}.${var.domain}"
  console_host = "${var.console_subdomain}.${var.domain}"
  api_url      = "https://${local.api_host}"
  console_url  = "https://${local.console_host}"
  jobs         = jsondecode(file("${path.module}/jobs.json"))
  bucket       = "${var.name}-files-${data.aws_caller_identity.this.account_id}"
  db_name      = "cueprise"

  db_class      = { small = "db.t4g.small", medium = "db.t4g.medium", large = "db.m7g.large" }[var.postgres_size]
  db_storage_gb = { small = 20, medium = 50, large = 100 }[var.postgres_size]
  cache_node    = { small = "cache.t4g.micro", medium = "cache.t4g.small", large = "cache.t4g.medium" }[var.postgres_size]
  cache_nodes   = var.postgres_size == "small" ? 1 : 2
  api_count     = var.postgres_size == "small" ? 1 : 2
  pool_max      = 15

  task_subnets = var.static_egress ? aws_subnet.private[*].id : aws_subnet.public[*].id

  generated_secret_names = ["DATABASE_URL", "JWT_SECRET", "SESSION_SECRET", "REDIS_PASSWORD", "LICENSE_KEY", "SCHEDULER_SHARED_SECRET"]
  datadog_secret_names   = var.datadog_enabled ? ["DD_API_KEY"] : []
  secret_names           = toset(concat(local.generated_secret_names, local.datadog_secret_names, nonsensitive(keys(var.partner_secrets))))

  secret_values = merge(
    var.partner_secrets,
    var.datadog_enabled ? { DD_API_KEY = var.datadog_api_key } : {},
    {
      DATABASE_URL            = "postgres://${local.db_name}:${random_password.db.result}@${aws_db_instance.main.address}:5432/${local.db_name}?sslmode=require"
      JWT_SECRET              = random_password.jwt.result
      SESSION_SECRET          = random_password.session.result
      REDIS_PASSWORD          = random_password.redis.result
      LICENSE_KEY             = var.license_key
      SCHEDULER_SHARED_SECRET = random_password.scheduler.result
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
      PORT                       = "8080"
      APP_NAME                   = "Cueprise"
      COMPANY_NAME               = var.company_name
      COMPANY_COUNTRY_CODE       = var.company_country_code
      SUPER_ADMIN_EMAIL          = var.super_admin_email
      DATABASE_POOL_MAX          = tostring(local.pool_max)
      REDIS_HOST                 = aws_elasticache_replication_group.main.primary_endpoint_address
      REDIS_PORT                 = "6379"
      REDIS_TLS                  = "true"
      LOCAL_SINGLE_INSTANCE_MODE = "false"
      CACHE_TENANT               = var.name
      TRUST_PROXY_HEADERS        = "true"
      TRUSTED_PROXY_HOPS         = "1"
      WEB_URL                    = local.console_url
      PUBLIC_URL                 = local.api_url
      CORS_ORIGINS               = local.console_url
      GOOGLE_REDIRECT_URI        = "${local.api_url}/v1/auth/sso/google/callback"
      STORAGE_DRIVER             = "s3"
      STORAGE_BUCKET             = aws_s3_bucket.files.id
      STORAGE_S3_REGION          = local.region
      SCHEDULER_AUTH_MODE        = "shared-secret"
      RENDER_DISPATCH            = "pull"
      RENDER_ENGINE_URL          = local.api_url
      PLAY_INTEGRITY_MODE        = "off"
      LICENSING_API_URL          = var.licensing_api_url
      LICENSE_OFFLINE_GRACE_DAYS = tostring(var.license_offline_grace_days)
    },
  )

  worker_keys = ["APP_ENV", "DATABASE_POOL_MAX", "STORAGE_DRIVER", "STORAGE_BUCKET", "STORAGE_S3_REGION", "RENDER_ENGINE_URL"]

  container_env     = [for k, v in local.engine_plain : { name = k, value = v }]
  worker_env        = [for k in local.worker_keys : { name = k, value = local.engine_plain[k] }]
  worker_secrets    = [for k in ["DATABASE_URL", "SCHEDULER_SHARED_SECRET"] : { name = k, valueFrom = aws_secretsmanager_secret.s[k].arn }]
  container_secrets = [for k in sort(tolist(local.secret_names)) : { name = k, valueFrom = aws_secretsmanager_secret.s[k].arn }]
  engine_image      = "${var.engine_image}:${var.image_tag}"

  # EventBridge cron has six fields and wants a ? in the day field that is not used.
  cron = {
    for j in local.jobs : j.name => format("cron(%s %s %s %s %s *)",
      split(" ", j.schedule)[0], split(" ", j.schedule)[1],
      split(" ", j.schedule)[4] == "*" ? split(" ", j.schedule)[2] : "?",
      split(" ", j.schedule)[3],
      split(" ", j.schedule)[4] == "*" ? "?" : split(" ", j.schedule)[4],
    )
  }
}

# Network: data stores in private subnets; tasks in public subnets, or private ones behind a NAT with a fixed IP.
resource "aws_vpc" "main" {
  cidr_block           = "10.30.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true
  tags                 = { Name = var.name }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = var.name }
}

resource "aws_subnet" "public" {
  count                   = 2
  vpc_id                  = aws_vpc.main.id
  availability_zone       = local.azs[count.index]
  cidr_block              = cidrsubnet(aws_vpc.main.cidr_block, 8, count.index)
  map_public_ip_on_launch = true
  tags                    = { Name = "${var.name}-public-${count.index}" }
}

resource "aws_subnet" "private" {
  count             = 2
  vpc_id            = aws_vpc.main.id
  availability_zone = local.azs[count.index]
  cidr_block        = cidrsubnet(aws_vpc.main.cidr_block, 8, count.index + 10)
  tags              = { Name = "${var.name}-private-${count.index}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
}

resource "aws_route_table_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

resource "aws_eip" "egress" {
  count  = var.static_egress ? 1 : 0
  domain = "vpc"
  tags   = { Name = "${var.name}-egress" }
}

resource "aws_nat_gateway" "egress" {
  count         = var.static_egress ? 1 : 0
  allocation_id = aws_eip.egress[0].id
  subnet_id     = aws_subnet.public[0].id
  depends_on    = [aws_internet_gateway.main]
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  dynamic "route" {
    for_each = aws_nat_gateway.egress
    content {
      cidr_block     = "0.0.0.0/0"
      nat_gateway_id = route.value.id
    }
  }
}

resource "aws_route_table_association" "private" {
  count          = 2
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

resource "aws_security_group" "alb" {
  name_prefix = "${var.name}-alb-"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "tasks" {
  name_prefix = "${var.name}-tasks-"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port       = 8080
    to_port         = 8080
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "data" {
  name_prefix = "${var.name}-data-"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.tasks.id]
  }

  ingress {
    from_port       = 6379
    to_port         = 6379
    protocol        = "tcp"
    security_groups = [aws_security_group.tasks.id]
  }
}

# Data plane.
resource "random_password" "db" {
  length  = 32
  special = false
}

resource "random_password" "redis" {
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

resource "aws_db_subnet_group" "main" {
  name       = var.name
  subnet_ids = aws_subnet.private[*].id
}

resource "aws_db_instance" "main" {
  identifier                = var.name
  engine                    = "postgres"
  engine_version            = "16"
  instance_class            = local.db_class
  allocated_storage         = local.db_storage_gb
  storage_encrypted         = true
  db_name                   = local.db_name
  username                  = local.db_name
  password                  = random_password.db.result
  db_subnet_group_name      = aws_db_subnet_group.main.name
  vpc_security_group_ids    = [aws_security_group.data.id]
  multi_az                  = var.postgres_size != "small"
  backup_retention_period   = 7
  deletion_protection       = true
  final_snapshot_identifier = "${var.name}-final"
  publicly_accessible       = false
}

resource "aws_elasticache_subnet_group" "main" {
  name       = var.name
  subnet_ids = aws_subnet.private[*].id
}

resource "aws_elasticache_replication_group" "main" {
  replication_group_id       = var.name
  description                = "Cueprise cache"
  engine                     = "valkey"
  engine_version             = "8.0"
  node_type                  = local.cache_node
  num_cache_clusters         = local.cache_nodes
  automatic_failover_enabled = local.cache_nodes > 1
  multi_az_enabled           = local.cache_nodes > 1
  transit_encryption_enabled = true
  at_rest_encryption_enabled = true
  auth_token                 = random_password.redis.result
  subnet_group_name          = aws_elasticache_subnet_group.main.name
  security_group_ids         = [aws_security_group.data.id]
}

# Storage: products/ is public read, everything else private.
resource "aws_s3_bucket" "files" {
  bucket = local.bucket
}

resource "aws_s3_bucket_public_access_block" "files" {
  bucket                  = aws_s3_bucket.files.id
  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = false
  restrict_public_buckets = false
}

resource "aws_s3_bucket_policy" "public_products" {
  bucket = aws_s3_bucket.files.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "PublicProducts"
      Effect    = "Allow"
      Principal = "*"
      Action    = "s3:GetObject"
      Resource  = "${aws_s3_bucket.files.arn}/products/*"
    }]
  })

  depends_on = [aws_s3_bucket_public_access_block.files]
}

# Secrets live in the account's Secrets Manager.
resource "aws_secretsmanager_secret" "s" {
  for_each = local.secret_names
  name     = "${var.name}/${each.key}"
}

resource "aws_secretsmanager_secret_version" "s" {
  for_each      = local.secret_names
  secret_id     = aws_secretsmanager_secret.s[each.key].id
  secret_string = local.secret_values[each.key]
}

# Identities.
data "aws_iam_policy_document" "ecs_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

locals {
  execution_secrets = {
    api     = [for s in aws_secretsmanager_secret.s : s.arn]
    render  = [aws_secretsmanager_secret.s["DATABASE_URL"].arn, aws_secretsmanager_secret.s["SCHEDULER_SHARED_SECRET"].arn]
    console = []
  }
}

# Each service has its own execution role, and only the engine reads every secret.
resource "aws_iam_role" "execution" {
  for_each           = local.execution_secrets
  name_prefix        = "${var.name}-${each.key}-exec-"
  assume_role_policy = data.aws_iam_policy_document.ecs_assume.json
}

resource "aws_iam_role_policy_attachment" "execution" {
  for_each   = local.execution_secrets
  role       = aws_iam_role.execution[each.key].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "execution_secrets" {
  for_each = { for k, v in local.execution_secrets : k => v if length(v) > 0 }
  role     = aws_iam_role.execution[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "secretsmanager:GetSecretValue"
      Resource = each.value
    }]
  })
}

resource "aws_iam_role" "task" {
  for_each           = toset(["api", "render"])
  name_prefix        = "${var.name}-${each.key}-task-"
  assume_role_policy = data.aws_iam_policy_document.ecs_assume.json
}

resource "aws_iam_role_policy" "task_storage" {
  for_each = aws_iam_role.task
  role     = each.value.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = "${aws_s3_bucket.files.arn}/*"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = aws_s3_bucket.files.arn
      },
    ]
  })
}

# Compute: the engine, the console and the pull render worker share one ECS cluster.
resource "aws_cloudwatch_log_group" "main" {
  name              = "/${var.name}"
  retention_in_days = 30
}

resource "aws_ecs_cluster" "main" {
  name = var.name
}

resource "aws_ecs_task_definition" "api" {
  family                   = "${var.name}-api"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 1024
  memory                   = 2048
  execution_role_arn       = aws_iam_role.execution["api"].arn
  task_role_arn            = aws_iam_role.task["api"].arn

  container_definitions = jsonencode([{
    name         = "api"
    image        = local.engine_image
    essential    = true
    portMappings = [{ containerPort = 8080 }]
    environment  = local.container_env
    secrets      = local.container_secrets
    logConfiguration = {
      logDriver = "awslogs"
      options   = { awslogs-group = aws_cloudwatch_log_group.main.name, awslogs-region = local.region, awslogs-stream-prefix = "api" }
    }
  }])
}

resource "aws_ecs_task_definition" "console" {
  family                   = "${var.name}-console"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 512
  memory                   = 1024
  execution_role_arn       = aws_iam_role.execution["console"].arn

  container_definitions = jsonencode([{
    name         = "console"
    image        = "${var.console_image}:${var.console_image_tag}"
    essential    = true
    portMappings = [{ containerPort = 8080 }]
    environment  = [{ name = "NEXT_PUBLIC_API_URL", value = "${local.api_url}/v1" }]
    logConfiguration = {
      logDriver = "awslogs"
      options   = { awslogs-group = aws_cloudwatch_log_group.main.name, awslogs-region = local.region, awslogs-stream-prefix = "console" }
    }
  }])
}

resource "aws_ecs_task_definition" "render" {
  family                   = "${var.name}-render"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 4096
  memory                   = 8192
  execution_role_arn       = aws_iam_role.execution["render"].arn
  task_role_arn            = aws_iam_role.task["render"].arn

  container_definitions = jsonencode([{
    name        = "render"
    image       = local.engine_image
    essential   = true
    entryPoint  = ["/usr/local/bin/render-media"]
    command     = ["worker"]
    environment = local.worker_env
    secrets     = local.worker_secrets
    logConfiguration = {
      logDriver = "awslogs"
      options   = { awslogs-group = aws_cloudwatch_log_group.main.name, awslogs-region = local.region, awslogs-stream-prefix = "render" }
    }
  }])
}

# Load balancer: host-based routing for the API and the console; HTTPS once DNS holds the validation record.
resource "aws_lb" "main" {
  name               = var.name
  load_balancer_type = "application"
  subnets            = aws_subnet.public[*].id
  security_groups    = [aws_security_group.alb.id]
}

resource "aws_lb_target_group" "api" {
  name        = "${var.name}-api"
  port        = 8080
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = aws_vpc.main.id

  health_check {
    path    = "/ready"
    matcher = "200"
  }
}

resource "aws_lb_target_group" "console" {
  name        = "${var.name}-console"
  port        = 8080
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = aws_vpc.main.id

  health_check {
    path    = "/"
    matcher = "200-399"
  }
}

resource "aws_acm_certificate" "main" {
  domain_name               = local.api_host
  subject_alternative_names = [local.console_host]
  validation_method         = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_acm_certificate_validation" "main" {
  count           = var.dns_confirmed ? 1 : 0
  certificate_arn = aws_acm_certificate.main.arn
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = var.dns_confirmed ? "redirect" : "fixed-response"

    dynamic "redirect" {
      for_each = var.dns_confirmed ? [1] : []
      content {
        port        = "443"
        protocol    = "HTTPS"
        status_code = "HTTP_301"
      }
    }

    dynamic "fixed_response" {
      for_each = var.dns_confirmed ? [] : [1]
      content {
        content_type = "text/plain"
        message_body = "Not found"
        status_code  = "404"
      }
    }
  }
}

resource "aws_lb_listener" "https" {
  count             = var.dns_confirmed ? 1 : 0
  load_balancer_arn = aws_lb.main.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate_validation.main[0].certificate_arn

  default_action {
    type = "fixed-response"

    fixed_response {
      content_type = "text/plain"
      message_body = "Not found"
      status_code  = "404"
    }
  }
}

locals {
  routes = {
    api     = { host = local.api_host, target = aws_lb_target_group.api.arn, priority = 10 }
    console = { host = local.console_host, target = aws_lb_target_group.console.arn, priority = 20 }
  }
  route_listener = var.dns_confirmed ? aws_lb_listener.https[0].arn : aws_lb_listener.http.arn
}

resource "aws_lb_listener_rule" "route" {
  for_each     = local.routes
  listener_arn = local.route_listener
  priority     = each.value.priority

  action {
    type             = "forward"
    target_group_arn = each.value.target
  }

  condition {
    host_header {
      values = [each.value.host]
    }
  }
}

resource "aws_ecs_service" "api" {
  name                              = "api"
  cluster                           = aws_ecs_cluster.main.id
  task_definition                   = aws_ecs_task_definition.api.arn
  desired_count                     = local.api_count
  launch_type                       = "FARGATE"
  health_check_grace_period_seconds = 300

  network_configuration {
    subnets          = local.task_subnets
    security_groups  = [aws_security_group.tasks.id]
    assign_public_ip = !var.static_egress
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.api.arn
    container_name   = "api"
    container_port   = 8080
  }

  depends_on = [aws_lb_listener_rule.route, aws_secretsmanager_secret_version.s, aws_iam_role_policy.execution_secrets["api"]]
}

resource "aws_ecs_service" "console" {
  name            = "console"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.console.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = local.task_subnets
    security_groups  = [aws_security_group.tasks.id]
    assign_public_ip = !var.static_egress
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.console.arn
    container_name   = "console"
    container_port   = 8080
  }

  depends_on = [aws_lb_listener_rule.route]
}

resource "aws_ecs_service" "render" {
  name            = "render"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.render.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = local.task_subnets
    security_groups  = [aws_security_group.tasks.id]
    assign_public_ip = !var.static_egress
  }

  depends_on = [aws_secretsmanager_secret_version.s, aws_iam_role_policy.execution_secrets["render"]]
}

# Scheduled jobs: EventBridge rules call the engine through an API destination that sends the shared secret.
resource "aws_cloudwatch_event_connection" "jobs" {
  name               = var.name
  authorization_type = "API_KEY"

  auth_parameters {
    api_key {
      key   = "Authorization"
      value = "Bearer ${random_password.scheduler.result}"
    }
  }
}

resource "aws_iam_role" "events" {
  name_prefix = "${var.name}-events-"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "events.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "events" {
  role = aws_iam_role.events.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "events:InvokeApiDestination"
      Resource = [for d in aws_cloudwatch_event_api_destination.job : d.arn]
    }]
  })
}

resource "aws_cloudwatch_event_api_destination" "job" {
  for_each                         = { for j in local.jobs : j.name => j }
  name                             = "${var.name}-${each.key}"
  connection_arn                   = aws_cloudwatch_event_connection.jobs.arn
  invocation_endpoint              = "${local.api_url}/internal/jobs/${each.key}"
  http_method                      = "POST"
  invocation_rate_limit_per_second = 1
}

resource "aws_cloudwatch_event_rule" "job" {
  for_each            = { for j in local.jobs : j.name => j }
  name                = "${var.name}-${each.key}"
  schedule_expression = local.cron[each.key]
}

resource "aws_cloudwatch_event_target" "job" {
  for_each = { for j in local.jobs : j.name => j }
  rule     = aws_cloudwatch_event_rule.job[each.key].name
  arn      = aws_cloudwatch_event_api_destination.job[each.key].arn
  role_arn = aws_iam_role.events.arn
  input    = "{}"
}
