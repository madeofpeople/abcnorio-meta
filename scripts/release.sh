#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
target="${1:-}"
shift || true
case "$target" in
  check)
    [[ $# -eq 0 ]] || { echo "Usage: just release check" >&2; exit 1; }
    bash scripts/release-check.sh
    ;;
  staging)
    if [[ $# -ne 0 ]]; then
      [[ $# -eq 2 && "$1" == plugin && "$2" == minor ]] || { echo "Usage: just release staging [plugin minor]" >&2; exit 1; }
      bash scripts/update-wp-plugin.sh staging "$2"
      echo "Plugin installed. Deploying Astro staging next; a failure does not undo the plugin installation."
    fi
    bash scripts/deploy-staging-simple.sh
    ;;
  preview)
    [[ $# -eq 0 ]] || { echo "Usage: just release preview" >&2; exit 1; }
    bash scripts/deploy-release.sh preview
    ;;
  production)
    [[ $# -eq 0 ]] || { echo "Usage: just release production" >&2; exit 1; }
    bash scripts/deploy-release.sh production
    ;;
  rollback)
    [[ $# -ge 1 && $# -le 2 ]] || { echo "Usage: just release rollback <target> [release-id]" >&2; exit 1; }
    bash scripts/rollback-release.sh "$@"
    ;;
  docs)
    [[ $# -eq 0 ]] || { echo "Usage: just release docs" >&2; exit 1; }
    bash scripts/deploy-docs.sh
    ;;
  *) echo "Usage: just release check | staging [plugin minor] | preview | production | rollback <target> [release-id] | docs" >&2; exit 1 ;;
esac
