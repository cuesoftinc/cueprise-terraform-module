#!/usr/bin/env bash
# Fails when a cloud module drifts from modules/contract: variables.tf and jobs.json must be byte-identical,
# and every contract output must exist in every module.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail=0
checked=0
for m in docker gcp aws azure; do
  for f in variables.tf jobs.json; do
    checked=$((checked + 1))
    if ! cmp -s "$ROOT/modules/contract/$f" "$ROOT/modules/$m/$f"; then echo "DRIFT modules/$m/$f differs from modules/contract/$f"; fail=1; fi
  done
  while read -r o; do
    checked=$((checked + 1))
    if ! grep -q "^output \"$o\" {" "$ROOT/modules/$m/outputs.tf"; then echo "MISSING output $o in modules/$m"; fail=1; fi
  done < <(sed -n 's/^output "\(.*\)" {/\1/p' "$ROOT/modules/contract/outputs.tf")
done
echo "contract check: $checked comparisons"
[ "$checked" -gt 0 ] || exit 1
[ "$fail" -eq 0 ] || exit 3
