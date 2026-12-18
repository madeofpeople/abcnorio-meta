#!/bin/bash
set -euo pipefail

ENV_FILE=".env"
POLL_INTERVAL_SECONDS="${POLL_INTERVAL_SECONDS:-2}"
MAX_WAIT_SECONDS="${MAX_WAIT_SECONDS:-1800}"

# Load env vars
if [ ! -f "$ENV_FILE" ]; then
    echo "error: $ENV_FILE not found in $(pwd)" >&2
    exit 1
fi
set -a
. "$ENV_FILE"
set +a

# Validate required env vars with clear messages
missing=()
for v in ASTRO_BUILD_WORKDIR_HOST_DIR ASTRO_BUILD_TRIGGER_SECRET; do
    if [ -z "${!v}" ]; then
        missing+=("$v")
    fi
done
if [ ${#missing[@]} -gt 0 ]; then
    echo "error: missing required env vars in $ENV_FILE: ${missing[*]}" >&2
    exit 1
fi

# Verify the staging source directory exists
STAGING_DIR="${ASTRO_BUILD_WORKDIR_HOST_DIR%/}/staging-site-frontend"
if [ ! -d "$STAGING_DIR" ]; then
    echo "error: staging directory not found: $STAGING_DIR (check ASTRO_BUILD_WORKDIR_HOST_DIR in $ENV_FILE)" >&2
    exit 1
fi

if ! command -v docker >/dev/null 2>&1; then
    echo "error: docker is required" >&2
    exit 1
fi

echo "Syncing Astro staging frontend to ${STAGING_DIR}..."
rsync -a --delete --exclude='node_modules' --exclude='.astro' --exclude='dist' --exclude='build' --exclude='build-archives' "../abcnorio-astro/site-frontend/" "${STAGING_DIR}/"

if [[ ! -f "${STAGING_DIR}/package-lock.json" ]]; then
    echo "error: package-lock.json missing in ${STAGING_DIR}" >&2
    exit 1
fi

echo "Starting astro-staging..."
docker compose -f compose.yml up -d --no-deps --force-recreate astro-staging

echo "Waiting for astro-staging health..."
deadline=$((SECONDS + MAX_WAIT_SECONDS))
while (( SECONDS < deadline )); do
    status="$(docker inspect --format '{{if .State.Running}}{{if .State.Health}}{{.State.Health.Status}}{{else}}running{{end}}{{else}}{{.State.Status}}{{end}}' astro-staging 2>/dev/null || true)"
    case "$status" in
        healthy|running)
            echo "astro-staging status: $status"
            echo "Staging deployed successfully"
            exit 0
            ;;
        starting|restarting)
            echo "astro-staging status: $status"
            ;;
        unhealthy|stopped|exited|dead)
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
docker compose -f compose.yml logs --tail=120 astro-staging >&2 || true
exit 1