#!/usr/bin/env bash
# uos-admin-access – restrict SSH to specific networks, with an
# automatic rollback if no confirmation arrives.
#
#   uos-admin-access show
#   uos-admin-access set "203.0.113.10/32 2001:db8::/48"   # or "any"
#   uos-admin-access confirm      # keep the new rules
#   uos-admin-access rollback     # restore the previous rules
#   uos-admin-access open-ui      # open the web UI 11443 to everyone (after the wizard)
#   uos-admin-access close-ui     # close it again (reachable via SSH tunnel only)
#
# After "set", the change is rolled back automatically after
# ROLLBACK_SECONDS unless "confirm" is called (from a NEW SSH connection).
set -euo pipefail

SETTINGS=/etc/uos-setup/settings.env
BACKUP=/etc/uos-setup/settings.env.bak
UNIT=uos-admin-rollback
ROLLBACK_SECONDS="${ROLLBACK_SECONDS:-180}"

[[ $EUID -eq 0 ]] || { echo "Please run with sudo." >&2; exit 1; }

valid_cidr() {
  local c="$1"
  [[ "$c" == "any" ]] && return 0
  python3 -c 'import ipaddress,sys; ipaddress.ip_network(sys.argv[1], strict=False)' "$c" 2>/dev/null
}

cancel_timer() {
  systemctl stop "${UNIT}.timer" 2>/dev/null || true
  systemctl reset-failed "${UNIT}.timer" "${UNIT}.service" 2>/dev/null || true
}

set_networks() { # set_networks <KEY> "<cidrs>"
  local key="$1" new="$2" c tmp
  [[ -n "$new" ]] || { echo "Usage: $0 set \"<cidr> [<cidr> ...]|any\"" >&2; exit 2; }
  for c in $new; do
    valid_cidr "$c" || { echo "Invalid network: $c" >&2; exit 2; }
  done
  if [[ " $new " == *" any "* ]] && [[ "$new" != "any" ]]; then
    echo "\"any\" must not be combined with other networks." >&2; exit 2
  fi
  cancel_timer
  # Do not overwrite an existing backup (last confirmed state).
  [[ -f "$BACKUP" ]] || cp -p "$SETTINGS" "$BACKUP"
  tmp="$(mktemp)"
  sed "s|^${key}=.*|${key}=\"${new}\"|" "$SETTINGS" > "$tmp"
  cat "$tmp" > "$SETTINGS"
  rm -f "$tmp"
  /usr/local/sbin/uos-firewall >/dev/null
  systemd-run --quiet --unit="$UNIT" --on-active="${ROLLBACK_SECONDS}" \
    /usr/local/sbin/uos-admin-access rollback
  echo "New ${key}: $new"
  echo "Automatic rollback in ${ROLLBACK_SECONDS}s unless confirmed (confirm)."
}

cmd="${1:-show}"
case "$cmd" in
  show)
    grep -E '^(ADMIN_CIDRS|UI_PUBLIC)=' "$SETTINGS"
    ufw status | grep -E 'admin-ssh|uos-webui' || true
    ;;
  set) set_networks ADMIN_CIDRS "${2:-}" ;;
  open-ui|close-ui)
    value=$([[ "$cmd" == open-ui ]] && echo true || echo false)
    tmp="$(mktemp)"
    if grep -q '^UI_PUBLIC=' "$SETTINGS"; then
      sed "s|^UI_PUBLIC=.*|UI_PUBLIC=\"${value}\"|" "$SETTINGS" > "$tmp"
    else
      cat "$SETTINGS" > "$tmp"; echo "UI_PUBLIC=\"${value}\"" >> "$tmp"
    fi
    cat "$tmp" > "$SETTINGS"
    rm -f "$tmp"
    /usr/local/sbin/uos-firewall >/dev/null
    echo "Web UI public: ${value}"
    ;;
  confirm)
    cancel_timer
    rm -f "$BACKUP"
    echo "Admin networks confirmed."
    ;;
  rollback)
    cancel_timer
    if [[ -f "$BACKUP" ]]; then
      cat "$BACKUP" > "$SETTINGS"
      rm -f "$BACKUP"
      /usr/local/sbin/uos-firewall >/dev/null
      echo "Rollback done: $(grep '^ADMIN_CIDRS=' "$SETTINGS")"
    else
      echo "No backup present – nothing to roll back."
    fi
    ;;
  *)
    echo "Usage: $0 {show|set|confirm|rollback|open-ui|close-ui}" >&2
    exit 2
    ;;
esac
