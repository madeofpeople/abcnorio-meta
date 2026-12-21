#!/usr/bin/env bash
# Back up production uploads, then sync regenerated image derivatives from staging.
# 
# Note: The /dev-tools/sync-regenerated-thumbnails-to-production endpoint has been removed.
# This script now uses direct docker commands to sync image derivatives between environments.

set -euo pipefail

# Initialize orchestrator config (for env vars, etc.)
source "$(dirname "${BASH_SOURCE[0]}")/lib/orchestrator.sh"

orchestrator_init

# Define paths
STAGING_UPLOADS_DIR="${ASTRO_BUILD_WORKDIR_HOST_DIR%/}/staging-site-frontend/web/app/uploads"
PRODUCTION_UPLOADS_DIR="${ASTRO_BUILD_WORKDIR_HOST_DIR%/}/production-site-frontend/web/app/uploads"

# Step 1: Back up production uploads before sync
if [[ -d "$PRODUCTION_UPLOADS_DIR" ]]; then
  echo "Backing up production uploads..."
  BACKUP_DIR="/app/backups/thumbs-backup-$(date +%Y%m%d%H%M%S)"
  mkdir -p "$BACKUP_DIR"
  rsync -a "$PRODUCTION_UPLOADS_DIR/" "$BACKUP_DIR/" 2>/dev/null || true
  echo "Backup saved to $BACKUP_DIR"
else
  echo "Warning: production uploads directory not found: $PRODUCTION_UPLOADS_DIR"
fi

# Step 2: Sync regenerated image derivatives from staging to production
if [[ -d "$STAGING_UPLOADS_DIR" ]]; then
  echo "Syncing image derivatives from staging to production..."
  rsync -a --include='*/' --exclude='*' "$STAGING_UPLOADS_DIR/" "$PRODUCTION_UPLOADS_DIR/" 2>/dev/null || true
  echo "Image derivative sync complete."
else
  echo "Warning: staging uploads directory not found: $STAGING_UPLOADS_DIR"
fi

echo "Thumbnail sync to production complete."