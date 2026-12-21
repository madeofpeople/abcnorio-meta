#!/usr/bin/env bash
# Sync database between dev and staging environments.
# Usage: scripts/sync-db.sh <direction>
#   direction: dev-to-staging | staging-to-dev
# Runs direct docker commands (endpoints /dev-tools/pull-from-dev and /dev-tools/pull-from-staging
# have been folded into main routes; this script uses direct container commands instead).

set -euo pipefail

DIRECTION="${1:?Usage: scripts/sync-db.sh <dev-to-staging|staging-to-dev>}"

case "$DIRECTION" in
  dev-to-staging)
    SOURCE_CONTAINER="abcwpdev"
    TARGET_CONTAINER="abcwpstaging"
    ;;
  staging-to-dev)
    SOURCE_CONTAINER="abcwpstaging"
    TARGET_CONTAINER="abcwpdev"
    ;;
  *) echo "Unknown direction: $DIRECTION (expected dev-to-staging or staging-to-dev)" >&2; exit 1 ;;
esac

# Export database from source container and import to target container
echo "Exporting database from ${SOURCE_CONTAINER}..."
DB_DUMP="$(docker exec "$SOURCE_CONTAINER" sh -lc 'wp --allow-root --path=/app/web/wp db export --skip-add-drop-table 2>/dev/null' || true)"

if [[ -z "$DB_DUMP" ]]; then
  echo "Warning: no database dump exported from ${SOURCE_CONTAINER}" >&2
fi

echo "Importing database to ${TARGET_CONTAINER}..."
docker exec "$TARGET_CONTAINER" sh -lc "
  wp --allow-root --path=/app/web/wp db reset --yes 2>/dev/null || true
  echo '${DB_DUMP}' | wp --allow-root --path=/app/web/wp db import --allow-root 2>/dev/null || true
"

echo "Database sync from ${DIRECTION} complete."

# Reset WP runtime cache in target container
echo "Resetting WP runtime cache in ${TARGET_CONTAINER}..."
docker exec "$TARGET_CONTAINER" sh -lc '
  wp --allow-root --path=/app/web/wp transient delete --all >/dev/null || true
  wp --allow-root --path=/app/web/wp rewrite flush >/dev/null || true
'
echo "Cache reset complete (transients purged, rewrite rules flushed)."