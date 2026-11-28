#!/usr/bin/env bash
# One entry point for a partner deployment: CLOUD=docker|gcp|aws|azure ./deploy.sh [partner.tfvars]
# Reads partner.tfvars, creates the remote state store (gcp, aws, azure), runs OpenTofu or Terraform, prints the DNS records.
# Secrets are read from the environment: TF_VAR_license_key and, when needed, TF_VAR_partner_secrets (a JSON object).
set -euo pipefail

CLOUD="${CLOUD:-}"
ROOT="$(cd "$(dirname "$0")" && pwd)"
TFVARS="$(cd "$(dirname "${1:-$ROOT/partner.tfvars}")" && pwd)/$(basename "${1:-$ROOT/partner.tfvars}")"
DRY_RUN="${DRY_RUN:-0}"

die() { echo "error: $*" >&2; exit 1; }

case "$CLOUD" in docker | gcp | aws | azure) ;; *) die "set CLOUD to docker, gcp, aws or azure" ;; esac
[ -f "$TFVARS" ] || die "$TFVARS not found: copy examples/$CLOUD/partner.tfvars.example to partner.tfvars and edit it"
[ -n "${TF_VAR_license_key:-}" ] || die "export TF_VAR_license_key with the licence key Cuesoft issued"

if command -v tofu >/dev/null 2>&1; then TF=tofu
elif command -v terraform >/dev/null 2>&1; then TF=terraform
else die "install OpenTofu (https://opentofu.org/docs/intro/install/) or Terraform 1.6 or newer"; fi

# Reads one string value from partner.tfvars.
tfvar() { sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\"\(.*\)\"[[:space:]]*\$/\1/p" "$TFVARS" | head -n1; }

run() { echo "+ $*"; [ "$DRY_RUN" = "1" ] || "$@"; }

DIR="$ROOT/examples/$CLOUD"
BACKEND=()

# A random suffix keeps the state store name unguessable; it is kept as a comment in partner.tfvars.
state_suffix() {
  local v
  v="$(sed -n 's/^# cueprise-state-suffix: \([a-f0-9]\{8\}\)$/\1/p' "$TFVARS" | head -n1)"
  if [ -z "$v" ]; then
    v="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
    [ "$DRY_RUN" = "1" ] || printf '\n# cueprise-state-suffix: %s\n' "$v" >>"$TFVARS"
  fi
  echo "$v"
}

# Cloud lookups are skipped on a dry run, which only prints what would happen.
lookup() { if [ "$DRY_RUN" = "1" ]; then echo "${DRY_VALUE:-dry-run}"; else "$@"; fi; }

state_store() {
  local project region id bucket sfx owner
  sfx="$(state_suffix)"
  case "$CLOUD" in
    gcp)
      project="$(tfvar project_id)"; region="$(tfvar region)"; region="${region:-us-central1}"
      [ -n "$project" ] || die "project_id is missing from $TFVARS"
      bucket="${project}-cueprise-tfstate-${sfx}"
      if [ "$DRY_RUN" != "1" ] && gcloud storage buckets describe "gs://$bucket" >/dev/null 2>&1; then
        owner="$(gcloud storage buckets describe "gs://$bucket" --format='value(projectNumber)')"
        id="$(gcloud projects describe "$project" --format='value(projectNumber)')"
        [ "$owner" = "$id" ] || die "bucket gs://$bucket exists but belongs to project $owner, not $project: refusing to use it"
      else
        run gcloud storage buckets create "gs://$bucket" --project "$project" --location "$region" \
          --uniform-bucket-level-access --public-access-prevention
        run gcloud storage buckets update "gs://$bucket" --project "$project" --versioning
      fi
      BACKEND=(-backend-config="bucket=$bucket" -backend-config="prefix=cueprise")
      ;;
    aws)
      region="$(tfvar region)"; region="${region:-us-east-1}"
      id="$(DRY_VALUE=000000000000 lookup aws sts get-caller-identity --query Account --output text)"
      bucket="cueprise-tfstate-${id}-${sfx}"
      if [ "$DRY_RUN" != "1" ] && aws s3api head-bucket --bucket "$bucket" --expected-bucket-owner "$id" >/dev/null 2>&1; then
        :
      elif [ "$DRY_RUN" != "1" ] && aws s3api head-bucket --bucket "$bucket" >/dev/null 2>&1; then
        die "bucket $bucket exists but is not owned by account $id: refusing to use it"
      else
        if [ "$region" = "us-east-1" ]; then
          run aws s3api create-bucket --bucket "$bucket" --region "$region"
        else
          run aws s3api create-bucket --bucket "$bucket" --region "$region" --create-bucket-configuration "LocationConstraint=$region"
        fi
        run aws s3api put-public-access-block --bucket "$bucket" \
          --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
        run aws s3api put-bucket-versioning --bucket "$bucket" --versioning-configuration Status=Enabled
        run aws s3api put-bucket-encryption --bucket "$bucket" \
          --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
      fi
      BACKEND=(-backend-config="bucket=$bucket" -backend-config="key=cueprise/terraform.tfstate" -backend-config="region=$region" -backend-config="use_lockfile=true")
      ;;
    azure)
      region="$(tfvar region)"; region="${region:-eastus}"
      id="$(tfvar subscription_id)"
      [ -n "$id" ] || die "subscription_id is missing from $TFVARS"
      local rg="cueprise-tfstate" account
      account="cueprisetf$(printf '%s' "${id//-/}" | cut -c1-6)${sfx}"
      run az group create --subscription "$id" --name "$rg" --location "$region" --output none
      # A storage account name is global; show only finds accounts in this subscription, so an existing one is ours.
      if [ "$DRY_RUN" = "1" ] || ! az storage account show --subscription "$id" -g "$rg" -n "$account" >/dev/null 2>&1; then
        run az storage account create --subscription "$id" -g "$rg" -n "$account" --location "$region" \
          --sku Standard_ZRS --min-tls-version TLS1_2 --allow-blob-public-access false --output none
      fi
      run az storage container create --subscription "$id" --account-name "$account" --name tfstate --auth-mode login --output none
      BACKEND=(-backend-config="resource_group_name=$rg" -backend-config="storage_account_name=$account" -backend-config="container_name=tfstate" -backend-config="key=cueprise.tfstate" -backend-config="use_azuread_auth=true" -backend-config="subscription_id=$id")
      ;;
  esac
}

print_dns() {
  echo
  echo "Create these DNS records at your DNS provider:"
  "$TF" -chdir="$DIR" output -json dns_records | python3 -c '
import json, sys
for r in json.load(sys.stdin):
    print("  %-8s %-45s %s" % (r["type"], r["name"], r["value"]))'
}

wait_for_dns() {
  if [ "${DNS_READY:-}" = "1" ]; then return; fi
  [ -t 0 ] || die "create the DNS records above, then run again with DNS_READY=1 to finish"
  read -r -p "Press Enter once the records exist (certificates are issued after this step)... " _
}

if [ "$CLOUD" != "docker" ]; then state_store; fi

if [ "$DRY_RUN" = "1" ]; then
  echo "dry run: would run $TF in $DIR with $TFVARS (backend args: ${BACKEND[*]:-none})"
  exit 0
fi

run "$TF" -chdir="$DIR" init -input=false "${BACKEND[@]}"
run "$TF" -chdir="$DIR" validate

case "$CLOUD" in
  docker)
    run "$TF" -chdir="$DIR" apply -input=false -auto-approve -var-file="$TFVARS"
    run docker compose -f "$DIR/deploy/docker-compose.yml" up -d
    print_dns
    ;;
  gcp)
    run "$TF" -chdir="$DIR" apply -input=false -auto-approve -var-file="$TFVARS"
    print_dns
    echo "Verify $(tfvar domain) in Google Search Console with the account running this script if the domain mappings report a verification error, then run again."
    ;;
  aws | azure)
    run "$TF" -chdir="$DIR" apply -input=false -auto-approve -var-file="$TFVARS" -var dns_confirmed=false
    print_dns
    wait_for_dns
    run "$TF" -chdir="$DIR" apply -input=false -auto-approve -var-file="$TFVARS" -var dns_confirmed=true
    ;;
esac

echo
echo "API:     $("$TF" -chdir="$DIR" output -raw api_url)"
echo "Console: $("$TF" -chdir="$DIR" output -raw console_url)"
echo "Health:  $("$TF" -chdir="$DIR" output -raw ready_url)"
echo "Sign in at the console with the super_admin_email from $TFVARS."
