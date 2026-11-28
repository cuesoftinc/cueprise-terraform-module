# Cueprise Terraform modules

One command deploys Cueprise (the engine API, the console, Postgres 16, Redis or Valkey, object storage, the scheduled jobs and the render worker) into your own cloud. Pick a target: `docker`, `gcp`, `aws` or `azure`. All four implement the same inputs and outputs (`modules/contract`), so a deployment moves between clouds by changing the target and a few lines of `partner.tfvars`.

The modules deploy the public Docker Hub images `cuesoft/cueprise` and `cuesoft/cueprise-client`. Nothing is built on your side.

## What you need

| Target | Prerequisites |
| --- | --- |
| all | OpenTofu or Terraform 1.6+, `bash`, `python3`, a domain you control, the licence key issued to you |
| docker | A Linux host with Docker and the Compose plugin, ports 80 and 443 open, outbound internet |
| gcp | A project with billing, `gcloud` signed in as an owner of the project, the domain verified in Google Search Console for that account |
| aws | `aws` CLI signed in to the target account with permission to create VPC, ECS, RDS, ElastiCache, S3, ACM, EventBridge and Secrets Manager resources |
| azure | `az` CLI signed in (Cloud Shell works) as Owner of the subscription, which also lets the module grant its own Key Vault roles |

## Deploy

```sh
git clone https://github.com/cuesoftinc/cueprise-terraform-module.git
cd cueprise-terraform-module
make tfvars CLOUD=<target>                                   # copies the example partner.tfvars: edit the values
export TF_VAR_license_key='...'                              # never write it in a file
export TF_VAR_partner_secrets='{"PAYSTACK_SECRET_KEY":"sk_live_..."}'   # optional
make deploy CLOUD=<target>
```

`make deploy` runs `deploy.sh`, which creates a private, versioned state bucket in your account (gcp, aws, azure), runs `tofu` (or `terraform`) and prints the DNS records to create. On aws and azure it stops after the first apply, shows the records, and finishes once you press Enter (or run again with `make deploy CLOUD=<target> DNS_READY=1`): certificates are issued only after your DNS holds them. `make deploy CLOUD=<target> DRY_RUN=1` prints what would happen and calls nothing.

To use a module directly instead:

```hcl
module "cueprise" {
  source            = "github.com/cuesoftinc/cueprise-terraform-module//modules/gcp?ref=v1.0.0"
  domain            = "example.com"
  image_tag         = "v1.0.0"
  console_image_tag = "sha-0000000"
  # see modules/contract/variables.tf for every input
}
```

## Inputs

The inputs are the same for every target and are defined in [`modules/contract/variables.tf`](modules/contract/variables.tf). The ones you set:

| Input | Meaning |
| --- | --- |
| `domain` | Your base domain. The API answers on `api.<domain>`, the console on `app.<domain>` (change with `api_subdomain`, `console_subdomain`) |
| `image_tag`, `console_image_tag` | Pinned versions; `latest` is refused. The engine publishes release tags; the console publishes `sha-<commit>` tags |
| `license_key` | The key issued to you. The engine checks it at `licensing_api_url` and keeps working for `license_offline_grace_days` (default 7) if that service is unreachable |
| `company_name`, `company_country_code`, `super_admin_email` | Seed the company profile and the first Owner at first boot |
| `partner_config`, `partner_secrets` | Your own engine settings and keys (payments, email, Google sign-in, Gemini). Secrets go to your cloud's secret store |
| `postgres_size` | `small`, `medium` or `large`, mapped to instance classes per cloud |
| `static_egress` | Fixed outbound IP (gcp and aws) |
| `datadog_enabled`, `datadog_api_key`, `datadog_site` | Optional Datadog |

Gemini: set `GEMINI_PROXY_URL` in `partner_config` and `GEMINI_PROXY_KEY` in `partner_secrets` for the Gemini gateway you run; without them the assistant features answer as unavailable.

Outputs on every target: `api_url`, `console_url`, `ready_url`, `dns_records`, `secret_refs` (names and references, never values) and `db_endpoint`.

## DNS records

`dns_records` lists what to create. Create them at your DNS provider, then re-run if the script asks.

| Target | Records |
| --- | --- |
| docker | `A` for the API, console and files hosts pointing at the host |
| gcp | the records Cloud Run reports for each domain mapping |
| aws | ACM validation `CNAME`s, then `CNAME`s to the load balancer |
| azure | `CNAME` to each app and an `asuid.<host>` `TXT` record |

## First sign-in

Open `console_url` and sign in with `super_admin_email`. Check `ready_url`: it returns 200 only when Postgres and Redis are healthy, so point an uptime monitor at it.

## Upgrade

Raise `image_tag` and `console_image_tag` in `partner.tfvars` and run `make deploy CLOUD=<target>` again. The engine applies its database migrations at boot with one instance running.

## Rollback

Set the previous tags and run `make deploy CLOUD=<target>` again. Migrations only move forward: restore a database backup (Cloud SQL, RDS and Flexible Server keep automatic backups; for docker, back up the `pgdata` volume) if a release changed the schema.

## Where things live

| | docker | gcp | aws | azure |
| --- | --- | --- | --- | --- |
| Engine and console | Compose services behind Caddy | Cloud Run | ECS Fargate behind an ALB | Container Apps |
| Postgres 16 | container | Cloud SQL, private IP | RDS, private subnets | Flexible Server, private network |
| Redis | Valkey container | Memorystore | ElastiCache (Valkey) | Azure Managed Redis |
| Storage | MinIO | Cloud Storage | S3 | Blob Storage |
| Scheduled jobs | cron container | Cloud Scheduler | EventBridge | Container Apps Jobs |
| Render | worker container | Cloud Run Job | ECS worker | Container App worker |
| Secrets | `deploy/` files, mode 0600 | Secret Manager | Secrets Manager | Key Vault |

The scheduled jobs and their schedules are in `modules/contract/jobs.json`.

## Good to know

- State holds generated passwords and your secrets: keep the state bucket private. The docker target writes `deploy/` (mode 0600 files): keep that directory private too.
- Docker: only Caddy is exposed, and it answers 404 for `/internal/*`; the cron and render containers call the engine on the private network.
- Memorystore (gcp) runs without TLS inside the private network because the engine has no setting for its private CA.
- Azure Blob: the container is private. The engine's Azure Blob driver uses one container and cannot publish only `products/`, so product pictures load only if you set `public_product_images = true`, which makes every file in the container public. The other targets expose only the `products/` prefix.
- EventBridge API destinations (aws) give up on a request after 5 seconds; long jobs keep running in the engine.
- Azure Container Apps have no fixed outbound IP, so `static_egress` is refused there; docker uses the host's address.
- The engine and the render worker share one scheduler secret; the engine has no separate render credential. Each workload has its own identity and sees only the secrets it needs.
- The engine connects to Postgres as the database owner: it has no separate migration user.
- Docker Hub rate-limits anonymous pulls; set `engine_image` and `console_image` to a mirror in your own registry if you hit it.

## Development

```sh
make help             # list the targets
make check            # format, contract, validate and lint, all in one
make contract-check   # cloud modules match modules/contract
make validate         # init and validate every module and example
make lint             # tflint on every module
make fmt              # format the Terraform files
```

## License

MIT. See [LICENSE](LICENSE).
