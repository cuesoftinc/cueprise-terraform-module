# Changelog

All notable changes to this module are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- Daily survey retention job removes old survey contacts and comments

## [1.0.0] - 2026-11-28

First release: Docker, Google Cloud, AWS and Azure modules for a partner Cueprise deploy.

### Added

- Shared module contract (`modules/contract`) that every target implements, with a contract check.
- Docker, GCP, AWS and Azure modules, each with an example.
- `deploy.sh` and a partner guide, with a least-privilege render job role on GCP.
- Makefile for deploy, validate and lint, and tflint on every module and example.
- MIT license.

### Fixed

- Docker secret files are written 0600 in 0700 directories.
- The render worker has its own environment and internal routes are blocked.
- The Caddy global block renders only when an ACME email is set.
- The render worker receives the public storage URL.
- Workload identities are split and Azure storage stays private.
- Module lock files are no longer tracked.
