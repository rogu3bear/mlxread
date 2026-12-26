#!/usr/bin/env bash
# scripts/rotate-secrets.sh — standard Cloudflare child-token rotation.
#
# Delegates to the shared rotator in ~/.local/share/dev-host/scripts, or to
# $CF_ROTATOR. The shared engine mints a child with the permissions declared in
# scripts/cf-rotate.conf, verifies it, and updates this repo's .env. Raw curl,
# no cfctl/keychain — runs unattended.
#
# See AGENTS.md § Cloudflare Token Doctrine.
#
# Usage:  ./scripts/rotate-secrets.sh [--dry-run]
set -euo pipefail
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(basename "$REPO_DIR")"
ROTATOR="${CF_ROTATOR:-$HOME/.local/share/dev-host/scripts/cf-rotate.sh}"
[[ -x "$ROTATOR" ]] || {
  echo "ERROR: shared rotator not found or not executable at: $ROTATOR" >&2
  echo "       set \$CF_ROTATOR to your shared cf-rotate.sh path." >&2
  exit 1
}
exec "$ROTATOR" "$REPO" "$@"
