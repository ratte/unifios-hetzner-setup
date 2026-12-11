#!/usr/bin/env bash
# uos-syslog-cleanup – limits the disk space used by device syslog files.
# Managed by unifios-hetzner-setup. Run daily by uos-syslog-cleanup.timer.
#
# UniFi writes one file per device and keeps it open, so deleting an active
# file does not free space. Files that are older than SYSLOG_RETENTION_DAYS are
# deleted, active files larger than MAX_FILE_MB are truncated in place.
set -euo pipefail

SETTINGS=/etc/uos-setup/settings.env
# shellcheck source=/dev/null
source "$SETTINGS"
: "${UOS_VOLUMES:?}"

RETENTION_DAYS="${SYSLOG_RETENTION_DAYS:-30}"
MAX_FILE_MB=200

log() { logger -t uos-syslog-cleanup -- "$*"; }

mapfile -t dirs < <(find "$UOS_VOLUMES" -type d -name remote -path '*/unifi/*' 2>/dev/null)
((${#dirs[@]} > 0)) || exit 0

deleted="$(find "${dirs[@]}" -type f -mtime "+${RETENTION_DAYS}" -print -delete | wc -l)"
truncated=0
while IFS= read -r -d '' f; do
  truncate -s 0 "$f"
  truncated=$((truncated + 1))
done < <(find "${dirs[@]}" -type f -size "+${MAX_FILE_MB}M" -print0)

if (( deleted + truncated > 0 )); then
  log "deleted ${deleted} file(s) older than ${RETENTION_DAYS} days, truncated ${truncated} file(s) > ${MAX_FILE_MB} MB"
fi
