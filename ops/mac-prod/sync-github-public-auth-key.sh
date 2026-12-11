#!/usr/bin/env bash
# Operator-only: synchronize the already-existing Mac PROD *publishable* key
# to the repository Actions secret used by EN/Cab1 production bundle builds.
# It must NEVER run from a PR, GitHub Actions or an untrusted checkout.
set -euo pipefail
set +x
umask 077

REPO='softdabtech/vitaloop'
SECRET_NAME='PROD_VITE_SUPABASE_ANON_KEY'
ENV_FILE='/srv/secrets/vitaloop/prod/supabase.env'

if [[ "${1:-}" != '--apply' ]]; then
  printf 'DRY RUN: no secret accessed and no GitHub changes made.\n'
  printf 'Target: %s / %s\n' "$REPO" "$SECRET_NAME"
  printf 'Run only on the trusted Mac PROD host with GitHub admin credentials: %s --apply\n' "$0"
  exit 0
fi

if [[ "${GITHUB_ACTIONS:-}" == 'true' ]]; then
  echo 'DENY: must not run in GitHub Actions.' >&2
  exit 2
fi
if ! command -v gh >/dev/null 2>&1; then
  echo 'BLOCKED: GitHub CLI (gh) is not available on this trusted host.' >&2
  exit 3
fi
if ! gh auth status >/dev/null 2>&1; then
  echo 'BLOCKED: GitHub CLI is not authenticated with repository Secrets permissions.' >&2
  exit 4
fi
if [[ ! -r "$ENV_FILE" ]]; then
  echo 'BLOCKED: protected Mac PROD env file is not readable by this operator.' >&2
  exit 5
fi

# Never print, log or write the key; Github CLI encrypts it at upload.
# Validate that the value is a publishable key, not a service-role credential.
awk -F= '$1=="SUPABASE_PUBLISHABLE_KEY" {v=substr($0, index($0, "=")+1); gsub(/^["\047]|["\047]$/, "", v); if (v ~ /^sb_publishable_[A-Za-z0-9_-]+$/ && length(v) >= 35) {print v; good=1} } END {if (!good) exit 6}' "$ENV_FILE" \
  | gh secret set "$SECRET_NAME" --repo "$REPO"

echo 'GitHub Actions public-key secret submitted. Trigger CI and require MAC_AUTH_GATEWAY_PASS before promotion.'
