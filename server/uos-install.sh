#!/usr/bin/env bash
# uos-install – install or upgrade UniFi OS Server.
# Managed by unifios-hetzner-setup.
#
#   uos-install              install UOS_VERSION from settings.env
#   uos-install 6.0.24       install/upgrade to this version
#   uos-install latest       install/upgrade to the newest release
#
# The download URL and SHA-256 checksum come from Ubiquiti's firmware API
# (fw-update.ui.com); the installer is only run if the checksum matches.
set -euo pipefail

SETTINGS=/etc/uos-setup/settings.env
STATE_DIR=/var/lib/uos-setup
CACHE_DIR=/var/cache/uos-setup
FW_API="https://fw-update.ui.com/api/firmware-latest"
WAIT_SECONDS=900

log() { echo "[$(date -Is)] uos-install: $*"; }
die() { log "ERROR: $*"; exit 1; }

[[ $EUID -eq 0 ]] || die "Please run as root."
# shellcheck source=/dev/null
source "$SETTINGS"
version="${1:-${UOS_VERSION:-latest}}"
[[ "$version" == "latest" || "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Invalid version: $version"

case "$(uname -m)" in
  x86_64)  platform=linux-x64 ;;
  aarch64) platform=linux-arm64 ;;
  *)       die "Unsupported architecture: $(uname -m)" ;;
esac

query="filter=eq~~product~~unifi-os-server&filter=eq~~platform~~${platform}"
if [[ "$version" != "latest" ]]; then
  IFS=. read -r major minor patch <<<"$version"
  query+="&filter=eq~~version_major~~${major}&filter=eq~~version_minor~~${minor}&filter=eq~~version_patch~~${patch}"
fi

log "Looking up UniFi OS Server ${version} (${platform})"
meta="$(curl -fsS --retry 5 --retry-delay 5 --max-time 30 "${FW_API}?${query}")" || die "Firmware API not reachable"
url="$(jq -r '._embedded.firmware[0]._links.data.href // empty' <<<"$meta")"
sha="$(jq -r '._embedded.firmware[0].sha256_checksum // empty' <<<"$meta")"
found="$(jq -r '._embedded.firmware[0].version // empty' <<<"$meta" | sed 's/^v//')"
[[ -n "$url" && "$sha" =~ ^[0-9a-f]{64}$ && -n "$found" ]] || die "Version ${version} not found in the firmware API"
[[ "$url" == https://fw-download.ubnt.com/* ]] || die "Unexpected download host: $url"

installed="$(cat "$STATE_DIR/installed-version" 2>/dev/null || true)"
if [[ "$installed" == "$found" ]] && systemctl is-active --quiet uosserver; then
  log "UniFi OS Server ${found} is already installed and running"
  exit 0
fi

# Requirement of the installer: >= 15 GB free in /home (container images, data).
free_gb="$(df --output=avail -BG /home | tail -n1 | tr -dc '0-9')"
(( free_gb >= 15 )) || die "Only ${free_gb} GB free in /home, the installer needs at least 15 GB"

mkdir -p "$CACHE_DIR"
installer="$CACHE_DIR/uosserver-installer-${found}"
if [[ ! -f "$installer" ]] || ! sha256sum -c --status <<<"$sha  $installer"; then
  log "Downloading ${url##*/}"
  curl -fSL --retry 5 --retry-delay 5 -o "$installer.part" "$url"
  sha256sum -c --status <<<"$sha  $installer.part" || { rm -f "$installer.part"; die "Checksum mismatch"; }
  mv "$installer.part" "$installer"
fi
chmod 700 "$installer"
log "Checksum OK (${sha:0:16}…)"

log "Running the installer (${installed:-new installation} → ${found})"
# The installer asks for confirmation; "yes" answers it. SIGPIPE of "yes" is expected.
set +o pipefail
yes | "$installer" --force-install
rc="${PIPESTATUS[1]}"
set -o pipefail
(( rc == 0 )) || die "Installer failed (exit code $rc)"

log "Waiting for UniFi OS (https://127.0.0.1:11443, max. $((WAIT_SECONDS / 60)) min)"
deadline=$((SECONDS + WAIT_SECONDS))
until curl -ks -o /dev/null --max-time 5 https://127.0.0.1:11443/; do
  (( SECONDS < deadline )) || die "UniFi OS does not answer on port 11443"
  sleep 10
done

echo "$found" > "$STATE_DIR/installed-version"
# Keep only the current installer in the cache.
find "$CACHE_DIR" -maxdepth 1 -name 'uosserver-installer-*' ! -name "${installer##*/}" -delete
log "UniFi OS Server ${found} is running"
