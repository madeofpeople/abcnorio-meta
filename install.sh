#!/usr/bin/env bash
# Fresh-machine install. Run from abcnorio-meta/.
# Usage: bash install.sh [--no-dev] | migrate-permissions-once

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" #where was the script run from
WORKSPACE_ROOT="$(dirname "$SCRIPT_DIR")"

NO_DEV=false
case "${1:-}" in
    "") ;;
    --no-dev) NO_DEV=true ;;
    migrate-permissions-once) ;;
    *) echo "Usage: bash install.sh [--no-dev] | migrate-permissions-once" >&2; exit 1 ;;
esac
if [[ $# -gt 1 ]]; then
    echo "Usage: bash install.sh [--no-dev] | migrate-permissions-once" >&2
    exit 1
fi

# Repo URLs. Edit here if this machine should install forks instead.
# Repo URLs - must be set via environment or .env (no hardcoded defaults)
REPO_ASTRO="${REPO_ASTRO:-}"
REPO_FUNC="${REPO_FUNC:-}"
REPO_ORCHESTRATOR="${REPO_ORCHESTRATOR:-}"
REPO_DOCS="${REPO_DOCS:-}"
REPO_WEBCOMPONENTS="${REPO_WEBCOMPONENTS:-}"

SHARED_UID=1000
SHARED_GID=2000
SHARED_GROUP="abcnorio"
STAGING_TAG_PREFIX="staging-deploy"
ASTRO_SOURCE_BRANCH="main"

load_compose_env() {
    if [[ ! -f "$SCRIPT_DIR/.env" ]]; then
        echo "==> Missing $SCRIPT_DIR/.env" >&2
        echo "    Create it first (or run install without migrate-permissions-once)." >&2
        exit 1
    fi

    # shellcheck disable=SC1091
    source "$SCRIPT_DIR/.env"
}

ensure_shared_group_contract() {
    local existing_group
    existing_group="$(getent group "$SHARED_GID" | cut -d: -f1 || true)"

    if [[ -n "$existing_group" && "$existing_group" != "$SHARED_GROUP" ]]; then
        echo "==> Host GID $SHARED_GID belongs to group '$existing_group', expected '$SHARED_GROUP'." >&2
        echo "    Resolve this collision manually before continuing." >&2
        exit 1
    fi

    if getent group "$SHARED_GROUP" >/dev/null 2>&1; then
        local name_gid
        name_gid="$(getent group "$SHARED_GROUP" | cut -d: -f3)"
        if [[ "$name_gid" != "$SHARED_GID" ]]; then
            echo "==> Group '$SHARED_GROUP' exists with GID $name_gid, expected $SHARED_GID." >&2
            echo "    Resolve this mismatch manually before continuing." >&2
            exit 1
        fi
        return
    fi

    echo "==> Creating shared host group $SHARED_GROUP:$SHARED_GID"
    sudo groupadd -g "$SHARED_GID" "$SHARED_GROUP"
}

apply_upload_permissions_contract() {
    load_compose_env

    local env root uploads_dir
    local envs=(dev staging)
    if [[ "$NO_DEV" == true ]]; then
        envs=(staging)
    fi

    ensure_shared_group_contract

    for env in "${envs[@]}"; do
        if [[ "$env" == dev ]]; then
            root="$DEV_HOST_ROOT"
        else
            root="$STAGING_HOST_ROOT"
        fi
        uploads_dir="${root%/}/bedrock/web/app/uploads"
        echo "==> Applying uploads contract to $uploads_dir"
        sudo install -d -o "$SHARED_UID" -g "$SHARED_GID" -m 2775 "$uploads_dir"
        sudo chown -R "$SHARED_UID:$SHARED_GID" "$uploads_dir"
        sudo find "$uploads_dir" -type d -exec chmod 2775 {} +
        sudo find "$uploads_dir" -type f -exec chmod 0664 {} +
    done
}

if [[ "${1:-}" == "migrate-permissions-once" ]]; then
    echo "==> Running one-time uploads permissions migration"
    apply_upload_permissions_contract
    echo "==> One-time migration complete"
    exit 0
fi

install_webcomponents_dependencies() {
    local webcomponents_dir="$WORKSPACE_ROOT/abcnorio-webcomponents"

    if [ ! -d "$webcomponents_dir" ]; then
        echo "==> abcnorio-webcomponents missing; cannot build webcomponents dist" >&2
        exit 1
    fi

    echo "==> Installing abcnorio-webcomponents dependencies..."
    (cd "$webcomponents_dir" && npm ci)
}

should_activate_plugin() {
    local env="$1"

    if ! bash "$SCRIPT_DIR/scripts/wp.sh" "$env" core is-installed >/dev/null 2>&1; then
        echo "==> $env WordPress not installed yet; after install or DB restore run: just wp cli $env plugin activate abcnorio-func"
        return 1
    fi

    if bash "$SCRIPT_DIR/scripts/wp.sh" "$env" plugin is-active abcnorio-func >/dev/null 2>&1; then
        echo "==> abcnorio-func already active in $env"
        return 1
    fi

    return 0
}

ensure_headless_theme_active() {
    local env="$1"

    if ! bash "$SCRIPT_DIR/scripts/wp.sh" "$env" core is-installed >/dev/null 2>&1; then
        echo "==> $env WordPress not installed yet; skip headless theme activation"
        return
    fi

    if ! bash "$SCRIPT_DIR/scripts/wp.sh" "$env" theme is-installed headless >/dev/null 2>&1; then
        echo "==> $env missing headless theme; rerun: bash \"$SCRIPT_DIR/scripts/bedrock-bootstrap.sh\"" >&2
        return
    fi

    if bash "$SCRIPT_DIR/scripts/wp.sh" "$env" theme is-active headless >/dev/null 2>&1; then
        echo "==> headless theme already active in $env"
        return
    fi

    echo "==> Activating headless theme in $env..."
    bash "$SCRIPT_DIR/scripts/wp.sh" "$env" theme activate headless
}

# --- 1. Install host packages ---
echo "==> Installing host packages..."
sudo apt-get update
sudo apt-get install -y git rsync composer just unzip php-zip php-xml php-curl curl ca-certificates gnupg

echo "==> Installing Node.js 22 (minimum 22.23.4)..."
sudo install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key \
    | sudo gpg --dearmor --batch --yes -o /etc/apt/keyrings/nodesource.gpg
echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_22.x nodistro main" \
    | sudo tee /etc/apt/sources.list.d/nodesource.list >/dev/null
sudo apt-get update
sudo apt-get install -y nodejs
# Node.js version check - support Node.js 20 LTS and above
# Use semver-inspired check that's future-proof
NODE_MAJOR=$(node -e 'console.log(parseInt(process.versions.node.split(".")[0]))')
if [ "$NODE_MAJOR" -lt 20 ]; then
    echo "==> Error: Node.js >= 20.0.0 required; found $(node -v)" >&2
    echo "    Edit abcnorio-meta/.env or reinstall Node.js if needed." >&2
    exit 1
fi
npm --version

# --- 6. Host swap (OOM safety valve for builds) - moved earlier for build safety
bash "$SCRIPT_DIR/scripts/setup-swap.sh"

# --- 6b. Install rootless docker
bash "$SCRIPT_DIR/scripts/setup-rootless-docker.sh"

# Normalize DOCKER_HOST: prefer .bashrc setting (from setup-rootless-docker.sh), fallback to default
if grep -q '^DOCKER_HOST=' ~/.bashrc 2>/dev/null; then
    export DOCKER_HOST="$(grep '^DOCKER_HOST=' ~/.bashrc | cut -d= -f2-)"
else
    export DOCKER_HOST="unix:///run/user/$(id -u)/docker.sock"
fi

# --- 2. Clone sibling repos ---
echo "==> Cloning sibling repos..."
[ -d "$WORKSPACE_ROOT/abcnorio-astro" ]        || git clone "$REPO_ASTRO"        "$WORKSPACE_ROOT/abcnorio-astro"
[ -d "$WORKSPACE_ROOT/abcnorio-func" ]         || git clone "$REPO_FUNC"         "$WORKSPACE_ROOT/abcnorio-func"
[ -d "$WORKSPACE_ROOT/abcnorio-orchestrator" ] || git clone "$REPO_ORCHESTRATOR" "$WORKSPACE_ROOT/abcnorio-orchestrator"
[ -d "$WORKSPACE_ROOT/abcnorio-docs" ]         || git clone "$REPO_DOCS"         "$WORKSPACE_ROOT/abcnorio-docs"
[ -d "$WORKSPACE_ROOT/abcnorio-webcomponents" ] || git clone "$REPO_WEBCOMPONENTS" "$WORKSPACE_ROOT/abcnorio-webcomponents"

if ! git -C "$WORKSPACE_ROOT/abcnorio-astro" show-ref --verify --quiet refs/heads/staging; then
    echo "==> Creating local Astro staging branch from origin/staging..."
    git -C "$WORKSPACE_ROOT/abcnorio-astro" fetch origin staging:refs/remotes/origin/staging
    git -C "$WORKSPACE_ROOT/abcnorio-astro" branch --track staging origin/staging
fi

echo "==> Installing deploy orchestrator dependencies..."
(cd "$WORKSPACE_ROOT/abcnorio-orchestrator" && npm ci)

install_webcomponents_dependencies

echo "==> Generating abcnorio-func Composer autoloader..."
(cd "$WORKSPACE_ROOT/abcnorio-func" && composer update --no-dev --optimize-autoloader --no-interaction)

echo "==> Building abcnorio-func assets (block editor and scheduler calendar)..."
(cd "$WORKSPACE_ROOT/abcnorio-func" && npm ci && ABCNORIO_COMPONENTS_DIST_SOURCE="$WORKSPACE_ROOT/abcnorio-webcomponents/dist" npm run build)

# --- 3. Copy env samples ---
echo "==> Copying env samples..."
[ -f "$SCRIPT_DIR/.env" ] || {
    cp "$SCRIPT_DIR/.env.sample" "$SCRIPT_DIR/.env"; echo "    created: $SCRIPT_DIR/.env";
    }
[ -f "$SCRIPT_DIR/wp/runtime.env" ] || { cp "$SCRIPT_DIR/wp/runtime.env.sample" "$SCRIPT_DIR/wp/runtime.env"; echo "    created: $SCRIPT_DIR/wp/runtime.env"; }
[ -f "$SCRIPT_DIR/wp/dev.env" ] || { cp "$SCRIPT_DIR/wp/dev.env.sample" "$SCRIPT_DIR/wp/dev.env"; echo "    created: $SCRIPT_DIR/wp/dev.env"; }
[ -f "$SCRIPT_DIR/wp/staging.env" ] || { cp "$SCRIPT_DIR/wp/staging.env.sample" "$SCRIPT_DIR/wp/staging.env"; echo "    created: $SCRIPT_DIR/wp/staging.env"; }
[ -f "$WORKSPACE_ROOT/abcnorio-orchestrator/.env" ] || { cp "$WORKSPACE_ROOT/abcnorio-orchestrator/.env.sample" "$WORKSPACE_ROOT/abcnorio-orchestrator/.env"; echo "    created: $WORKSPACE_ROOT/abcnorio-orchestrator/.env"; }

# --- Validate .env files ---
load_compose_env

# Validate repo URLs are configured
echo $REPO_ASTRO;
echo $REPO_FUNC;
echo $REPO_ORCHESTRATOR;
echo $REPO_WEBCOMPONENTS;
echo $REPO_DOCS;

if [ -z "$REPO_ASTRO" ] || [ -z "$REPO_FUNC" ] || [ -z "$REPO_ORCHESTRATOR" ] || [ -z "$REPO_DOCS" ] || [ -z "$REPO_WEBCOMPONENTS" ]; then
    echo "==> Error: All repository URLs must be configured." >&2
    echo "    Set them in abcnorio-meta/.env or export before running install." >&2
    echo "    Required: REPO_ASTRO REPO_FUNC REPO_ORCHESTRATOR REPO_DOCS REPO_WEBCOMPONENTS" >&2
    exit 1
fi

# Check that .env has been configured (was created from sample or already existed)
if [ ! -s "$SCRIPT_DIR/.env" ]; then
    echo "==> Error: $SCRIPT_DIR/.env is empty or missing critical values." >&2
    echo "    This file was created from .env.sample - please edit it with proper values." >&2
    echo "    Required at minimum: DB_HOST, DB_NAME, DB_USER, WP_URL, and salts." >&2
    exit 1
fi

# Quick check for commonly-missing WP env vars
grep -q '^DB_HOST=' "$SCRIPT_DIR/.env" || {
    echo "==> Warning: DB_HOST not set in $SCRIPT_DIR/.env" >&2
    echo "    Edit $SCRIPT_DIR/.env and set DB_HOST before continuing." >&2
    exit 1
}
grep -q '^DB_NAME=' "$SCRIPT_DIR/.env" || {
    echo "==> Warning: DB_NAME not set in $SCRIPT_DIR/.env" >&2
    echo "    Edit $SCRIPT_DIR/.env and set DB_NAME before continuing." >&2
    exit 1
}
grep -q '^DB_USER=' "$SCRIPT_DIR/.env" || {
    echo "==> Warning: DB_USER not set in $SCRIPT_DIR/.env" >&2
    echo "    Edit $SCRIPT_DIR/.env and set DB_USER before continuing." >&2
    exit 1
}
mkdir -p "$SCRIPT_DIR/build/astro/build-archives"

# --- 4. Single-source Astro contract ---
echo "==> Single-source Astro contract: editable source stays in site-frontend; staging output is generated from that source."

# --- 5. Bootstrap bedrock dirs ---
echo "==> Building plugin release required by staging Bedrock..."
STAGING_PLUGIN_VERSION="$(node - "$SCRIPT_DIR/wp/bootstrap/staging/bedrock.composer.lock" <<'NODE'
const fs = require('fs');
const lock = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));
const plugin = lock.packages.find((pkg) => pkg.name === 'madeofpeople/abcnorio-func');
if (!plugin || !/^[0-9]+\.[0-9]+\.[0-9]+$/.test(plugin.version)) {
    throw new Error('Staging Composer lock must pin an abcnorio-func release version.');
}
process.stdout.write(plugin.version);
NODE
)"
bash "$SCRIPT_DIR/scripts/build-plugin-release.sh" "v$STAGING_PLUGIN_VERSION"

echo "==> Bootstrapping Bedrock..."
if [[ "$NO_DEV" == true ]]; then
    bash "$SCRIPT_DIR/scripts/bedrock-bootstrap.sh" staging
else
    bash "$SCRIPT_DIR/scripts/bedrock-bootstrap.sh"
fi

echo "==> Applying deterministic uploads permissions contract..."
apply_upload_permissions_contract

# Normalize DOCKER_HOST: prefer .bashrc setting (from setup-rootless-docker.sh), fallback to default
if grep -q '^DOCKER_HOST=' ~/.bashrc 2>/dev/null; then
    export DOCKER_HOST="$(grep '^DOCKER_HOST=' ~/.bashrc | cut -d= -f2-)"
else
    export DOCKER_HOST="unix:///run/user/$(id -u)/docker.sock"
fi

# -- 7. Bring stack up
echo "----------------------------------------"
echo "==> Bringing stack up (full rebuild)..."
if [[ "$NO_DEV" == true ]]; then
    (cd "$SCRIPT_DIR" && COMPOSE_PROFILES= docker compose up -d --build)
    bash "$SCRIPT_DIR/scripts/seed-install.sh" --no-dev
else
    (cd "$SCRIPT_DIR" && docker compose up -d --build)
    (cd "$SCRIPT_DIR" && docker compose up -d --build abcwpdev)
    echo "==> Validating dev plugin mount contract..."
    (cd "$SCRIPT_DIR" && docker compose exec -T abcwpdev sh -lc 'set -euo pipefail; test -f /app/web/app/plugins/abcnorio-func/custom-func.php')
    bash "$SCRIPT_DIR/scripts/seed-install.sh"

    if should_activate_plugin dev; then
        echo "==> Activating abcnorio-func in dev..."
        bash "$SCRIPT_DIR/scripts/wp.sh" dev plugin activate abcnorio-func
    fi
    ensure_headless_theme_active dev
fi

if should_activate_plugin staging; then
    echo "==> Activating abcnorio-func in staging..."
    bash "$SCRIPT_DIR/scripts/wp.sh" staging plugin activate abcnorio-func
fi

ensure_headless_theme_active staging

# -- 8. Install fail2ban
bash "$SCRIPT_DIR/scripts/setup-fail2ban.sh"

# --- 9. Done ---
echo ""
echo "Install complete. Verify credentials and environment settings:"
echo "  - abcnorio-meta/.env"
echo "  - abcnorio-meta/wp/runtime.env"
echo "  - abcnorio-meta/wp/staging.env"
echo "  - abcnorio-meta/wp/staging/bedrock/.env"
echo "  - abcnorio-orchestrator/.env"
if [[ "$NO_DEV" != true ]]; then
    echo "  - abcnorio-meta/wp/dev.env"
    echo "  - abcnorio-meta/wp/dev/bedrock/.env"
fi
echo ""
echo "Then run:"
echo "  just stack up"
echo "  just --list"
echo ""
echo "For fresh WordPress trees, visit each env's /wp/wp-admin/install.php or restore a DB backup."
echo "After install or restore, activate plugin if needed:"
echo "  just wp cli staging plugin activate abcnorio-func"
if [[ "$NO_DEV" != true ]]; then
    echo "  just wp cli dev plugin activate abcnorio-func"
    echo ""
    echo "Dev Astro expects active abcnorio-func and real REST content."
fi
echo ""
echo "Staging and production frontend paths remain incomplete until deployments run."
echo "astro-prod restarting before first deployment is expected."
