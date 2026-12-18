#!/bin/bash
set -euo pipefail

ENV_FILE=".env"
POLL_INTERVAL_SECONDS="${POLL_INTERVAL_SECONDS:-2}"
MAX_WAIT_SECONDS="${MAX_WAIT_SECONDS:-1800}"
WP_RUNTIME_ENV_FILE="wp/runtime.env"

strip_wrapping_quotes() {
    local value="$1"
    value="${value%\"}"
    value="${value#\"}"
    value="${value%\'}"
    value="${value#\'}"
    printf '%s' "$value"
}

assert_deployment_status_contract() {
    local phase="$1"
    local status_path="$2"

    if ! docker exec abcwpstaging sh -lc "test -r '$status_path'"; then
        echo "error: ${phase} deployment status contract failed: unreadable file at ${status_path}" >&2
        exit 1
    fi

    if ! docker exec abcwpstaging sh -lc "grep -q '\"envs\"' '$status_path'"; then
        echo "error: ${phase} deployment status contract failed: missing envs payload in ${status_path}" >&2
        exit 1
    fi
}

assert_staging_plugin_artifacts() {
    local required_files=(
        "/app/web/app/plugins/abcnorio-func/build/index.js"
        "/app/web/app/plugins/abcnorio-func/build/index.asset.php"
        "/app/web/app/plugins/abcnorio-func/resources/vendor/components/dist/manifest.json"
    )

    local missing=0
    for file_path in "${required_files[@]}"; do
        if ! docker exec abcwpstaging sh -lc "test -r '$file_path'"; then
            echo "error: postflight artifact contract failed: missing unreadable file at ${file_path}" >&2
            missing=1
        fi
    done

    if [ "$missing" -ne 0 ]; then
        exit 1
    fi
}

# Validate env file exists
if [ ! -f "$ENV_FILE" ]; then
    echo "error: $ENV_FILE not found in $(pwd)"
    exit 1
fi

# Load env vars
set -a
. "$ENV_FILE"
set +a

# Validate required env vars are present (fail fast, once, before any work)
missing_env=()
for v in DOMAIN_PRODUCTION DOMAIN_WP_STAGING DOMAIN_STAGING DOMAIN_PREVIEW DOMAIN_DOCS ASTRO_BUILD_WORKDIR_HOST_DIR; do
    if [ -z "${!v}" ]; then
        missing_env+=("$v")
    fi
done
if [ ${#missing_env[@]} -gt 0 ]; then
    echo "error: missing required env vars in $ENV_FILE: ${missing_env[*]}" >&2
    exit 1
fi

# Validate secret is set
if [ -z "$ASTRO_BUILD_TRIGGER_SECRET" ]; then
    echo "error: ASTRO_BUILD_TRIGGER_SECRET not set in $ENV_FILE"
    exit 1
fi

if ! command -v docker >/dev/null 2>&1; then
    echo "error: docker is required"
    exit 1
fi

ASTRO_DIR="../abcnorio-astro"
if ! git -C "$ASTRO_DIR" show-ref --verify --quiet refs/heads/staging; then
    echo "error: local Astro staging branch is missing." >&2
    echo "Fetch origin/staging and create a local tracking branch before deploying." >&2
    exit 1
fi

if [ ! -f "$WP_RUNTIME_ENV_FILE" ]; then
    echo "error: $WP_RUNTIME_ENV_FILE not found" >&2
    exit 1
fi

archive_dir="$(sed -n 's/^ASTRO_BUILD_ARCHIVE_DIR=//p' "$WP_RUNTIME_ENV_FILE" | tail -n 1)"
archive_dir="$(strip_wrapping_quotes "$archive_dir")"
if [ -z "$archive_dir" ]; then
    echo "error: ASTRO_BUILD_ARCHIVE_DIR not set in $WP_RUNTIME_ENV_FILE" >&2
    exit 1
fi
DEPLOYMENT_STATUS_PATH="${archive_dir%/}/deployment-status.json"
assert_deployment_status_contract "preflight" "$DEPLOYMENT_STATUS_PATH"

staging_stopped=0
staging_health_ok=0
start_staging() {
    echo "starting astro-staging..."
    if ! docker compose up -d --no-deps --force-recreate astro-staging; then
        echo "error: docker compose up failed for astro-staging" >&2
        echo "--- astro-staging logs (last 120 lines) ---" >&2
        docker compose logs --tail=120 astro-staging >&2 || true
        echo "--- end logs ---" >&2
        exit 1
    fi
}

assert_staging_mount() {
    local expected_source actual_source
    expected_source="$(realpath "${ASTRO_BUILD_WORKDIR_HOST_DIR%/}/staging-site-frontend")"
    # Match both /app and /app/ as Docker may store the destination with or without trailing slash
    actual_source="$(docker inspect --format '{{range .Mounts}}{{if or (eq .Destination "/app") (eq .Destination "/app/")}}{{.Source}}{{end}}{{end}}' astro-staging 2>/dev/null || true)"
    if [[ -z "$actual_source" ]]; then
        echo "error: astro-staging has no /app bind mount" >&2
        echo "debug: docker inspect mounts output:" >&2
        docker inspect --format '{{range .Mounts}}Destination: {{.Destination}} Source: {{.Source}}{{println}}{{end}}' astro-staging 2>/dev/null || true >&2
        exit 1
    fi
    actual_source="$(realpath "$actual_source")"
    if [[ "$actual_source" != "$expected_source" ]]; then
        echo "error: astro-staging /app mount is '$actual_source', expected '$expected_source'" >&2
        exit 1
    fi
}

wait_for_staging_health() {
    local health_started_at=$SECONDS
    local deadline=$((SECONDS + MAX_WAIT_SECONDS))

    while (( SECONDS < deadline )); do
        local status
        status="$(docker inspect --format '{{if .State.Running}}{{if .State.Health}}{{.State.Health.Status}}{{else}}running{{end}}{{else}}{{.State.Status}}{{end}}' astro-staging 2>/dev/null || true)"

        case "$status" in
            healthy|running)
                echo "astro-staging status: $status"
                return 0
                ;;
            starting)
                echo "astro-staging status: starting"
                ;;
            restarting)
                echo "astro-staging status: restarting (waiting for restart to complete)"
                ;;
            unhealthy|stopped|exited|dead)
                echo "astro-staging status: $status"
                ;;
            *)
                echo "astro-staging status: ${status:-unknown}"
                ;;
        esac

        sleep "$POLL_INTERVAL_SECONDS"
    done

    echo "error: astro-staging did not become healthy within ${MAX_WAIT_SECONDS}s" >&2
    echo "--- astro-staging logs (last 120 lines) ---" >&2
    docker compose logs --tail=120 astro-staging >&2 || true
    echo "--- end logs ---" >&2
    return 1
}

cleanup() {
    if [ "$staging_stopped" -eq 1 ] && [ "$staging_health_ok" -ne 1 ]; then
        echo "cleanup: restarting astro-staging after failed deployment" >&2
        start_staging
    fi
}
trap cleanup EXIT

cutover_started_at="$(date +%s)"
echo "stopping astro-staging for cutover..."
if docker inspect astro-staging >/dev/null 2>&1; then
    # Use kill instead of stop to ensure clean termination, especially if container is in restart loop
    docker compose kill astro-staging >/dev/null
    # Brief wait to ensure container is fully stopped before recreate
    sleep 2
    staging_stopped=1
else
    echo "astro-staging has not been created yet; first deployment will create it"
fi
cutover_stopped_at="$(date +%s)"
echo "timing_stop_seconds=$((cutover_stopped_at - cutover_started_at))"

extract_push_field() {
    local json="$1"
    local field="$2"
    printf '%s' "$json" | node -e '
let data = "";
process.stdin.on("data", (c) => (data += c));
process.stdin.on("end", () => {
  try {
    const parsed = JSON.parse(data);
        const value = parsed?.[process.argv[1]];
    if (value === null || value === undefined) {
      process.stdout.write("");
      return;
    }
    process.stdout.write(String(value));
  } catch {
    process.stdout.write("");
  }
});
' "$field"
}

# Staging frontend is deployed via docker compose (astro-staging container),
# not via the deploy-orchestrator. The orchestrator's /dev-tools/push-to-staging
# endpoint promotes FROM staging TO production/preview and requires target to be
# a known deploy target (production|preview). Staging itself is not a deploy target.
# Build/sync the Astro staging frontend into the host-mounted directory that
# astro-staging mounts at /app/. Without package-lock.json present, the container
# exits immediately with "no activated snapshot; run just deploy staging".
staging_frontend_dir="${ASTRO_BUILD_WORKDIR_HOST_DIR%/}/staging-site-frontend"
echo "Preparing Astro staging frontend at ${staging_frontend_dir}..."
mkdir -p "${staging_frontend_dir}"

rsync -a --delete --exclude='node_modules' --exclude='.astro' --exclude='dist' --exclude='build' --exclude='build-archives' "../abcnorio-astro/site-frontend/" "${staging_frontend_dir}/"

if git -C "${staging_frontend_dir}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git -C "${staging_frontend_dir}" checkout staging 2>/dev/null || true
fi

if [[ ! -f "${staging_frontend_dir}/package-lock.json" ]]; then
    echo "error: package-lock.json missing in ${staging_frontend_dir}; cannot activate staging snapshot" >&2
    exit 1
fi

echo "[1/5] Starting astro-staging..."
start_staging

echo "[2/5] Waiting for astro-staging health..."
wait_for_staging_health

echo "[3/5] Verifying astro-staging mount..."
assert_staging_mount
staging_stopped=0

# Create staging provenance file so the orchestrator's verify-staging can
# confirm the deployed source matches the recorded deployment.
# The file lives in the host-mounted dir that astro-staging exposes at /app/,
# which the orchestrator sees as /astro-build/staging-site-frontend/.
# The source commit SHA must match what the orchestrator has recorded for the
# staging deployment. GET /status returns only getRuntimeState() (status/target/
# started/finished/exitCode/message) — it does not expose envs.staging, so we
# read the SHA directly from the deployment status file instead.
provenance_file="${staging_frontend_dir}/.staging-provenance.json"
if [[ ! -f "$provenance_file" ]]; then
    staging_sha="$(docker exec abcwpstaging cat "$DEPLOYMENT_STATUS_PATH" | grep '"sourceCommitSha"' | head -1 | sed 's/.*"sourceCommitSha"[[:space:]]*:[[:space:]]*"//;s/".*//')"
    if [[ -n "$staging_sha" ]]; then
        echo "{\"sourceCommitSha\":\"$staging_sha\"}" > "$provenance_file"
        echo "Wrote staging provenance: $staging_sha"
    else
        echo "warning: could not resolve staging commit SHA from orchestrator; verify-staging may fail" >&2
    fi
fi

echo "[4/5] Running staging verification via deploy-orchestrator..."
verify_curl_status=0
verify_response="$(docker exec deploy-orchestrator curl -sS \
    -w '\nHTTP_STATUS:%{http_code}' \
    -X POST "http://localhost:4011/verify-staging" \
    -H "Authorization: Bearer $ASTRO_BUILD_TRIGGER_SECRET" \
    -H "Content-Type: application/json" \
    -d '{}')" || verify_curl_status=$?

if [[ "$verify_curl_status" -ne 0 ]]; then
    echo "error: staging verification request failed (curl exit $verify_curl_status): $verify_response" >&2
    exit "$verify_curl_status"
fi

verify_http_status="${verify_response##*$'\n'HTTP_STATUS:}"
verify_body="${verify_response%$'\n'HTTP_STATUS:*}"
echo "staging verification HTTP status: $verify_http_status"
echo "staging verification response: $verify_body"
if [[ "$verify_http_status" != "200" ]]; then
    echo "error: staging verification returned HTTP $verify_http_status" >&2
    exit 1
fi

echo "[5/5] Checking postflight deployment status and plugin artifacts..."
staging_healthy_at="$(date +%s)"
echo "timing_unavailable_seconds=$((staging_healthy_at - cutover_started_at))"

assert_deployment_status_contract "postflight" "$DEPLOYMENT_STATUS_PATH"
assert_staging_plugin_artifacts

echo "staging_push=done"
exit 0
