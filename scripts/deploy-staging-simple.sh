#!/usr/bin/env bash
set -euo pipefail

META_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="$META_DIR/.env"
readonly POLL_INTERVAL_SECONDS=2
readonly MAX_WAIT_SECONDS=1800

cd "$META_DIR"

staging_stopped=0
staging_ready=0

restart_staging_after_failure() {
  if [[ "$staging_stopped" -eq 1 && "$staging_ready" -ne 1 ]]; then
    echo "cleanup: restarting astro-staging after failed deployment" >&2
    docker compose -f compose.yml up -d --no-deps astro-staging || {
      echo "cleanup: failed to restart astro-staging" >&2
    }
  fi
}
trap restart_staging_after_failure EXIT

if [[ ! -f "$ENV_FILE" ]]; then
  echo "error: required env file not found: $ENV_FILE" >&2
  exit 1
fi

set -a
# shellcheck source=/dev/null
source "$ENV_FILE"
set +a

missing=0
for name in ASTRO_BUILD_WORKDIR_HOST_DIR ASTRO_BUILD_TRIGGER_SECRET; do
  if [[ -z "${!name:-}" ]]; then
    echo "error: missing required env var in $ENV_FILE: $name" >&2
    missing=1
  fi
done
if [[ "$missing" -ne 0 ]]; then
  exit 1
fi

STAGING_DIR="${ASTRO_BUILD_WORKDIR_HOST_DIR%/}/staging-site-frontend"
if [[ ! -d "$STAGING_DIR" ]]; then
  echo "error: staging directory not found: $STAGING_DIR" >&2
  exit 1
fi
if [[ ! -f "$STAGING_DIR/package-lock.json" ]]; then
  echo "error: package-lock.json not found in staging directory: $STAGING_DIR" >&2
  exit 1
fi
if ! command -v docker >/dev/null 2>&1; then
  echo "error: docker is required" >&2
  exit 1
fi

echo "Syncing Astro staging frontend to ${STAGING_DIR}..."
rsync -a --delete \
  --exclude='node_modules' \
  --exclude='.astro' \
  --exclude='dist' \
  --exclude='build' \
  --exclude='build-archives' \
  "../abcnorio-astro/site-frontend/" \
  "${STAGING_DIR}/"

if docker inspect astro-staging >/dev/null 2>&1; then
  staging_stopped=1
fi

echo "Starting astro-staging..."
docker compose -f compose.yml up -d --no-deps --force-recreate astro-staging
staging_stopped=0

echo "Waiting for astro-staging health..."
deadline=$((SECONDS + MAX_WAIT_SECONDS))
while (( SECONDS < deadline )); do
  status="$(docker inspect --format '{{if .State.Running}}{{if .State.Health}}{{.State.Health.Status}}{{else}}running{{end}}{{else}}{{.State.Status}}{{end}}' astro-staging 2>/dev/null || true)"
  case "$status" in
    healthy|running)
      staging_ready=1
      staging_stopped=0
      echo "astro-staging status: $status"
      echo "Staging deployed successfully"
      exit 0
      ;;
    starting|restarting)
      echo "astro-staging status: $status"
      ;;
    stopped|exited|dead)
      staging_stopped=1
      echo "astro-staging status: $status"
      echo "--- astro-staging logs (last 120 lines) ---" >&2
      docker compose -f compose.yml logs --tail=120 astro-staging >&2 || true
      exit 1
      ;;
    unhealthy)
      echo "astro-staging status: $status"
      echo "--- astro-staging logs (last 120 lines) ---" >&2
      docker compose -f compose.yml logs --tail=120 astro-staging >&2 || true
      exit 1
      ;;
    *)
      echo "astro-staging status: ${status:-unknown}"
      ;;
  esac
  sleep "$POLL_INTERVAL_SECONDS"
done

echo "error: astro-staging did not become healthy within ${MAX_WAIT_SECONDS}s" >&2
echo "--- astro-staging logs (last 120 lines) ---" >&2
docker compose -f compose.yml logs --tail=120 astro-staging >&2 || true
exit 1
