#!/usr/bin/env bash
# Copy media uploads between dev and staging environments.
# Usage: scripts/copy-media.sh <dev-to-staging|staging-to-dev>
# Note: The /dev-tools/copy-media-to-staging and /dev-tools/copy-media-to-dev endpoints have been removed.
# This script now uses direct rsync commands between directories.

set -euo pipefail

DIRECTION="${1:?Usage: scripts/copy-media.sh <dev-to-staging|staging-to-dev>}"

case "$DIRECTION" in
  dev-to-staging)
    SOURCE_DIR="${ASTRO_BUILD_WORKDIR_HOST_DIR%/}/dev-site-frontend/web/app/uploads"
    TARGET_DIR="${ASTRO_BUILD_WORKDIR_HOST_DIR%/}/staging-site-frontend/web/app/uploads"
    STATUS_KEY="copyMediaToStagingFromDev"
    ;;
  staging-to-dev)
    SOURCE_DIR="${ASTRO_BUILD_WORKDIR_HOST_DIR%/}/staging-site-frontend/web/app/uploads"
    TARGET_DIR="${ASTRO_BUILD_WORKDIR_HOST_DIR%/}/dev-site-frontend/web/app/uploads"
    STATUS_KEY="copyMediaFromStagingToDev"
    ;;
  *) echo "Unknown direction: $DIRECTION (expected dev-to-staging or staging-to-dev)" >&2; exit 1 ;;
esac

# Check source directory exists
if [[ ! -d "$SOURCE_DIR" ]]; then
  echo "Error: source uploads directory not found: $SOURCE_DIR" >&2
  exit 1
fi

# Check target directory exists
if [[ ! -d "$TARGET_DIR" ]]; then
  echo "Error: target uploads directory not found: $TARGET_DIR" >&2
  exit 1
fi

# Sync media uploads using rsync
echo "Copying media uploads from $DIRECTION..."
rsync -a --delete \
  --exclude='node_modules' \
  --exclude='.astro' \
  --exclude='dist' \
  --exclude='build' \
  "$SOURCE_DIR/" "$TARGET_DIR/"

echo "Media copy from $DIRECTION complete."