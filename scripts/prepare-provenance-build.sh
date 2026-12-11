#!/usr/bin/env bash
# Prints verified Docker build arguments. This script never invokes Docker.
set -euo pipefail

ROOT="${SOURCE_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
SOURCE_REPO="${SOURCE_REPO:-softdabtech/vitaloop}"
RELEASE_ID="${RELEASE_ID:-v2.1.1-c10-baseline-$(date -u +%Y%m%dT%H%M%SZ)}"
BUILD_TIMESTAMP="${BUILD_TIMESTAMP:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"

if [[ -n "$(git -C "$ROOT" status --porcelain)" ]]; then
  echo "Refusing provenance preparation: source tree is dirty: $ROOT" >&2
  exit 1
fi

GIT_SHA="$(git -C "$ROOT" rev-parse HEAD)"
if [[ ! "$GIT_SHA" =~ ^[0-9a-f]{40}$ ]]; then
  echo "Refusing provenance preparation: invalid Git SHA" >&2
  exit 1
fi

printf 'GIT_SHA=%s\nRELEASE_ID=%s\nBUILD_TIMESTAMP=%s\nSOURCE_REPO=%s\n' \
  "$GIT_SHA" "$RELEASE_ID" "$BUILD_TIMESTAMP" "$SOURCE_REPO"
