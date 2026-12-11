#!/usr/bin/env bash
# uos-cert – Let's Encrypt certificate for the UniFi OS web UI (port 11443).
# Managed by unifios-hetzner-setup.
#
#   uos-cert issue     request the certificate (certbot standalone on port 80)
#                      if UOS_DOMAIN resolves to this server, then deploy it
#   uos-cert deploy    copy the current certificate into UniFi OS and restart it
#                      (also the certbot deploy hook, run after every renewal)
#   uos-cert show      show the certificate UniFi OS currently serves
#
# UniFi OS (unifi-core) replaces its certificate with a self-signed one if the
# certificate does not match the key or expires in less than 7 days. Let's
# Encrypt renews 30 days before expiry, so that never happens in normal operation.
set -euo pipefail

SETTINGS=/etc/uos-setup/settings.env
# shellcheck source=/dev/null
source "$SETTINGS"
: "${UOS_DOMAIN:?}" "${LETSENCRYPT_EMAIL:?}" "${UOS_VOLUMES:?}"

LIVE_DIR="/etc/letsencrypt/live/${UOS_DOMAIN}"
UOS_CONFIG_DIR="${UOS_VOLUMES}/uosserver_data/_data/unifi-core/config"

log() { echo "[$(date -Is)] uos-cert: $*"; logger -t uos-cert -- "$*" 2>/dev/null || true; }
die() { log "ERROR: $*"; exit 1; }

[[ $EUID -eq 0 ]] || die "Please run as root."

# All IPv4 addresses of this server (primary IP and, if configured, Floating IP).
local_ips() { ip -4 -o addr show scope global | awk '{ sub(/\/.*/, "", $4); print $4 }'; }

dns_points_here() {
  local a ip mine
  a="$(dig +short A "$UOS_DOMAIN" @1.1.1.1 2>/dev/null | grep -E '^[0-9.]+$' || true)"
  [[ -n "$a" ]] || return 1
  mine="$(local_ips)"
  for ip in $a; do
    grep -qx "$ip" <<<"$mine" || return 1
  done
  # Note: a Floating IP that is configured here but still assigned to another
  # server also passes this check; certbot then simply fails (harmless).
  return 0
}

cmd_deploy() {
  [[ -s "$LIVE_DIR/fullchain.pem" && -s "$LIVE_DIR/privkey.pem" ]] || die "No certificate in $LIVE_DIR"
  [[ -d "$UOS_CONFIG_DIR" ]] || die "UniFi OS config directory missing: $UOS_CONFIG_DIR"
  local owner
  owner="$(stat -c '%U:%G' "$UOS_CONFIG_DIR")"
  install -m 0644 -o "${owner%%:*}" -g "${owner##*:}" "$LIVE_DIR/fullchain.pem" "$UOS_CONFIG_DIR/unifi-core.crt.new"
  install -m 0600 -o "${owner%%:*}" -g "${owner##*:}" "$LIVE_DIR/privkey.pem" "$UOS_CONFIG_DIR/unifi-core.key.new"
  mv "$UOS_CONFIG_DIR/unifi-core.crt.new" "$UOS_CONFIG_DIR/unifi-core.crt"
  mv "$UOS_CONFIG_DIR/unifi-core.key.new" "$UOS_CONFIG_DIR/unifi-core.key"
  log "Certificate copied, restarting UniFi OS"
  systemctl restart uosserver
  local deadline=$((SECONDS + 600))
  until curl -ks -o /dev/null --max-time 5 https://127.0.0.1:11443/; do
    (( SECONDS < deadline )) || die "UniFi OS does not answer after the restart"
    sleep 5
  done
  log "Certificate active: $(openssl x509 -noout -enddate -in "$UOS_CONFIG_DIR/unifi-core.crt")"
}

cmd_issue() {
  if ! dns_points_here; then
    log "${UOS_DOMAIN} does not point to this server yet ($(dig +short A "$UOS_DOMAIN" @1.1.1.1 | xargs)) – skipped"
    return 1
  fi
  if [[ -s "$LIVE_DIR/fullchain.pem" ]]; then
    cmd_deploy
    return
  fi
  log "Requesting certificate for ${UOS_DOMAIN}"
  # The deploy hook copies the certificate into UniFi OS now and after every
  # renewal (certbot.timer); it is stored in the renewal configuration.
  certbot certonly --standalone --non-interactive --agree-tos \
    --email "$LETSENCRYPT_EMAIL" -d "$UOS_DOMAIN" \
    --preferred-challenges http --http-01-port 80 \
    --deploy-hook "/usr/local/sbin/uos-cert deploy"
}

cmd_show() {
  echo | openssl s_client -connect 127.0.0.1:11443 -servername "$UOS_DOMAIN" 2>/dev/null \
    | openssl x509 -noout -subject -issuer -enddate
}

case "${1:-}" in
  issue)  cmd_issue ;;
  deploy) cmd_deploy ;;
  show)   cmd_show ;;
  *)      echo "Usage: $0 {issue|deploy|show}" >&2; exit 2 ;;
esac
