#!/usr/bin/env bash
# Start the abcnorio development stack via Docker Compose.
# Checks prerequisites before running `docker compose up -d --build`.
# Safe to re-run; idempotent - will start already-running containers gracefully.

set -euo pipefail

META_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT_DIR="$META_DIR"

# --- 1. Verify Docker is available ---
if ! command -v docker &>/dev/null; then
    echo "==> Docker not found. Please ensure Docker is installed and running." >&2
    echo "    Run: bash $SCRIPT_DIR/install.sh  (or see installation docs)" >&2
    exit 1
fi

# --- 2. Verify Docker is running ---
if ! docker info &>/dev/null; then
    echo "==> Docker appears not to be running. Please start Docker Desktop / daemon." >&2
    exit 1
fi

# --- 3. Check if stack is already up ---
# If containers for the main env are running, we consider the stack up.
# We check for the wordpressdev container as a proxy.
if docker ps --format '{{.Names}}' | grep -q 'abcwpdev'; then
    echo "==> Development stack appears to be already running."
    echo "    Containers: abcwpdev (dev WordPress)"
    echo "    Use: just stack up  or  docker compose -f compose.yml ps"
    read -p "    Re-run compose up anyway? (y/N) " -n 1 -r
    echo ""
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        echo "==> Skipped. Stack left as-is."
        exit 0
    fi
fi

# --- 4. Run docker compose up ---
echo "==> Bringing development stack up..."
echo "    (this may take a few minutes on first run)"

# Use docker compose from the meta directory
cd "$SCRIPT_DIR"

# Build and start the stack
# We build with --pull=missing to avoid unnecessary pulls if images exist
docker compose up -d --build

echo ""
echo "==> Development stack is starting."
echo ""
echo "> Containers starting:"
echo "  - abcwpdev  (dev WordPress environment)"
echo "  - abcwpstaging (staging WordPress environment)"
echo "  - abcnorio-meta-proxy  (Caddy reverse proxy)"
echo "  - abcnorio-meta-webcomponents  (frontend assets)"
echo ""
echo "> To view logs:     docker compose logs -f"
echo "> To check status:  docker compose ps"
echo "> To stop:          docker compose down"
echo ""
echo "> Editor: Zed will edit files directly on the host filesystem."
echo "> Changes are immediate - no need to rebuild for code changes."
echo ""
echo "When containers are ready, you can run CLI commands:"
echo "  docker compose exec -T abcwpdev sh -lc '...'"
echo ""
echo "Happy development!"