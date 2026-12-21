#!/usr/bin/env bash
set -euo pipefail

META_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="$META_DIR/.env"
readonly POLL_INTERVAL_SECONDS=2
readonly MAX_WAIT_SECONDS=600

TARGET="${1:-}"
case "$TARGET" in
  production)
    BUILD_PATH_ENV=PRODUCTION_BUILD_PATH
    ;;
  preview)
    BUILD_PATH_ENV=PREVIEW_BUILD_PATH
    ;;
  *)
    echo "Invalid target: ${TARGET:-<missing>} (expected: preview|production)" >&2
    exit 1
    ;;
esac

if [[ ! -f "$ENV_FILE" ]]; then
  echo "error: required env file not found: $ENV_FILE" >&2
  exit 1
fi

set -a
# shellcheck source=/dev/null
source "$ENV_FILE"
set +a

missing=0
for name in ASTRO_BUILD_TRIGGER_SECRET "$BUILD_PATH_ENV"; do
  if [[ -z "${!name:-}" ]]; then
    echo "error: missing required env var in $ENV_FILE: $name" >&2
    missing=1
  fi
done
if [[ "$missing" -ne 0 ]]; then
  exit 1
fi

ORCHESTRATOR_URL="${ORCHESTRATOR_URL:-http://127.0.0.1:${ORCHESTRATOR_PORT:-4011}}"
ORCHESTRATOR_URL="${ORCHESTRATOR_URL%/}"

if ! curl -fsS --max-time 5 "$ORCHESTRATOR_URL/health" >/dev/null; then
  echo "error: orchestrator is not reachable at $ORCHESTRATOR_URL/health" >&2
  exit 1
fi

if ! response="$(curl -fsS --max-time 30 \
  -X POST "$ORCHESTRATOR_URL/promote-staging" \
  -H "Authorization: Bearer $ASTRO_BUILD_TRIGGER_SECRET" \
  -H "Content-Type: application/json" \
  -d "{\"target\":\"$TARGET\"}")"; then
  echo "error: orchestrator rejected the $TARGET promotion request" >&2
  exit 1
fi
printf '%s\n' "$response"

fetch_runtime() {
  curl -fsS --max-time 10 \
    -H "Authorization: Bearer $ASTRO_BUILD_TRIGGER_SECRET" \
    "$ORCHESTRATOR_URL/status"
}

runtime_status() {
  node -e '
    let input = "";
    process.stdin.on("data", (chunk) => (input += chunk));
    process.stdin.on("end", () => {
      const parsed = JSON.parse(input);
      const runtime = parsed?.runtime;
      if (!runtime || typeof runtime !== "object") {
        throw new Error("status response is missing runtime state");
      }
      process.stdout.write(String(runtime.status || ""));
    });
  '
}

runtime_target() {
  node -e '
    let input = "";
    process.stdin.on("data", (chunk) => (input += chunk));
    process.stdin.on("end", () => {
      const parsed = JSON.parse(input);
      const runtime = parsed?.runtime;
      if (!runtime || typeof runtime !== "object") {
        throw new Error("status response is missing runtime state");
      }
      process.stdout.write(String(runtime.target || ""));
    });
  '
}

runtime_failure_message() {
  node -e '
    let input = "";
    process.stdin.on("data", (chunk) => (input += chunk));
    process.stdin.on("end", () => {
      const parsed = JSON.parse(input);
      const runtime = parsed?.runtime || {};
      const exitCode = runtime.exitCode ?? "unknown";
      const message = runtime.message || "no details";
      process.stdout.write(`${exitCode}: ${message}`);
    });
  '
}

started_at="$SECONDS"
while (( SECONDS - started_at < MAX_WAIT_SECONDS )); do
  status_payload="$(fetch_runtime)"
  current_status="$(printf '%s' "$status_payload" | runtime_status)"
  current_target="$(printf '%s' "$status_payload" | runtime_target)"

  if [[ "$current_target" == "$TARGET" ]]; then
    case "$current_status" in
      done)
        echo "$TARGET promotion completed."
        exit 0
        ;;
      failed)
        echo "error: $TARGET promotion failed: $(printf '%s' "$status_payload" | runtime_failure_message)" >&2
        exit 1
        ;;
    esac
  fi

  sleep "$POLL_INTERVAL_SECONDS"
done

echo "error: timed out waiting for $TARGET promotion after ${MAX_WAIT_SECONDS}s" >&2
exit 1