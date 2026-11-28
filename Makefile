CLOUD     ?=
DRY_RUN   ?= 0
DNS_READY ?=
TFVARS    ?= partner.tfvars
TF        ?= $(shell command -v tofu 2>/dev/null || command -v terraform 2>/dev/null || echo tofu)
TARGETS   := docker gcp aws azure
MODULES   := $(TARGETS) contract

.DEFAULT_GOAL := help
.PHONY: help tfvars deploy validate lint fmt fmt-check contract-check check

help: ## List the targets
	@awk 'BEGIN {FS = ":.*## "} /^[a-zA-Z_-]+:.*## / {printf "  %-16s %s\n", $$1, $$2}' $(MAKEFILE_LIST)
	@echo ""
	@echo "Variables: CLOUD=docker|gcp|aws|azure  DRY_RUN=1  DNS_READY=1  TFVARS=partner.tfvars"

tfvars: ## Copy the example partner.tfvars for CLOUD (edit it before deploying)
	@case "$(CLOUD)" in docker|gcp|aws|azure) ;; *) echo "error: set CLOUD to docker, gcp, aws or azure" >&2; exit 1 ;; esac
	@[ ! -f "$(TFVARS)" ] || { echo "error: $(TFVARS) already exists" >&2; exit 1; }
	cp examples/$(CLOUD)/partner.tfvars.example $(TFVARS)

deploy: ## Deploy to CLOUD (needs TF_VAR_license_key; DRY_RUN=1 prints only; DNS_READY=1 finishes aws and azure)
	CLOUD="$(CLOUD)" DRY_RUN="$(DRY_RUN)" DNS_READY="$(DNS_READY)" ./deploy.sh "$(TFVARS)"

validate: ## Run init and validate on every example and module
	@set -e; for d in $(addprefix examples/,$(TARGETS)) $(addprefix modules/,$(MODULES)); do \
		echo "== $$d"; \
		$(TF) -chdir=$$d init -backend=false -input=false >/dev/null; \
		$(TF) -chdir=$$d validate; \
	done

lint: ## Run tflint on every module
	@set -e; for m in $(TARGETS); do echo "== modules/$$m"; tflint --config=.tflint.hcl --chdir=modules/$$m; done
	@echo "== modules/contract"; tflint --chdir=modules/contract

fmt: ## Format all Terraform files
	$(TF) fmt -recursive

fmt-check: ## Fail when a Terraform file is not formatted
	$(TF) fmt -recursive -check

contract-check: ## Check the cloud modules match modules/contract
	scripts/check-contract.sh

check: fmt-check contract-check validate lint ## Run every check
