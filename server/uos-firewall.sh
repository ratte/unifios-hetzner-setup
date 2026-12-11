#!/usr/bin/env bash
# uos-firewall – host firewall (ufw) for the UniFi OS Server.
# Managed by unifios-hetzner-setup. Idempotent, can be run again at any time.
#
# Public (devices):  8080/tcp (inform), 3478/udp (STUN), 80/tcp (Let's Encrypt)
# Optional:          5514/udp (device syslog, additionally filtered by the
#                    nftables allowlist "inet uos_syslog"), 8444 + 8880–8882/tcp
#                    (guest portal), 6789/tcp (speed test)
# Restricted:        SSH_PORT/tcp from ADMIN_CIDRS, 11443/tcp (web UI) from UI_CIDRS
#                    ("any" = everywhere)
#
# Rootless podman publishes ports through pasta, i.e. normal host sockets, so
# ufw filters them (unlike Docker's iptables rules).
set -euo pipefail

SETTINGS=/etc/uos-setup/settings.env
[[ -r "$SETTINGS" ]] || { echo "Missing: $SETTINGS" >&2; exit 1; }
# shellcheck source=/dev/null
source "$SETTINGS"
: "${ADMIN_CIDRS:?ADMIN_CIDRS not set}" "${UI_CIDRS:?UI_CIDRS not set}"
SSH_PORT="${SSH_PORT:-2222}"
UI_PORT=11443

ufw default deny incoming >/dev/null
ufw default allow outgoing >/dev/null

# Remove rules that this script manages and that depend on settings (highest number first).
mapfile -t old_rules < <(ufw status numbered 2>/dev/null \
  | awk -F'[][]' '/# (admin-ssh|admin-ui|uos-opt-)/ { gsub(/ /, "", $2); print $2 }' | sort -rn)
for n in "${old_rules[@]}"; do
  ufw --force delete "$n" >/dev/null
done

allow_from() { # allow_from "<cidrs>" <port> <comment>
  local cidr
  for cidr in $1; do
    if [[ "$cidr" == "any" ]]; then
      ufw allow "$2/tcp" comment "$3" >/dev/null
    else
      ufw allow from "$cidr" to any port "$2" proto tcp comment "$3" >/dev/null
    fi
  done
}

allow_from "$ADMIN_CIDRS" "$SSH_PORT" admin-ssh
allow_from "$UI_CIDRS" "$UI_PORT" admin-ui

# Devices and certificate renewal
ufw allow 8080/tcp comment 'uos-inform' >/dev/null
ufw allow 3478/udp comment 'uos-stun' >/dev/null
ufw allow 80/tcp comment 'uos-letsencrypt' >/dev/null

if [[ "${ENABLE_REMOTE_SYSLOG:-false}" == "true" ]]; then
  ufw allow 5514/udp comment 'uos-opt-syslog' >/dev/null
fi
if [[ "${ENABLE_GUEST_PORTAL:-false}" == "true" ]]; then
  ufw allow 8444/tcp comment 'uos-opt-portal-https' >/dev/null
  ufw allow 8880:8882/tcp comment 'uos-opt-portal-http' >/dev/null
fi
if [[ "${ENABLE_SPEEDTEST:-false}" == "true" ]]; then
  ufw allow 6789/tcp comment 'uos-opt-speedtest' >/dev/null
fi

ufw --force enable >/dev/null
ufw status verbose
