#!/usr/bin/env bash
# uos-syslog-allowlist – keeps the nftables set "inet uos_syslog allowed_v4" current.
# Managed by unifios-hetzner-setup. Run every minute by uos-syslog-allowlist.timer.
#
# Allowed are all IPv4 addresses from which UniFi accepted an /inform request
# (HTTP 200) within the last WINDOW_HOURS hours – i.e. the current, possibly
# dynamic, public addresses of the adopted devices. Unknown senders get HTTP 400
# on /inform and are not counted. Everything else on 5514/udp is dropped.
set -euo pipefail

SETTINGS=/etc/uos-setup/settings.env
# shellcheck source=/dev/null
source "$SETTINGS"
: "${UOS_VOLUMES:?}"

LOG_DIR="${UOS_VOLUMES}/uosserver_data/_data/unifi/logs"
WINDOW_HOURS="${WINDOW_HOURS:-24}"
NFT_TABLE="inet uos_syslog"
NFT_SET="allowed_v4"
IPV4_RE='^((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\.){3}(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])$'

log() { logger -t uos-syslog-allowlist -- "$*"; }

log_files() {
  local f
  for f in "$LOG_DIR/access.log.1" "$LOG_DIR/access.log"; do
    [[ -r "$f" ]] && echo "$f"
  done
  return 0
}

# Start of the time window in the time zone of the log (the container may use
# UTC while the host uses local time). Timestamp format in access.log:
#   [2026-12-11T05:21:49,400+01:00] [ 192.0.2.10 -> inform-2  ] POST  200 4ms    /inform
window_start() {
  local last="$1" off tz
  off="$(tail -n1 "$last" | sed -nE 's/^\[[0-9T:-]{19}[,.][0-9]+([+-][0-9]{2}:[0-9]{2})\].*/\1/p')"
  if [[ "$off" =~ ^([+-])([0-9]{2}):([0-9]{2})$ ]]; then
    # POSIX TZ uses the inverted sign: +01:00 -> UTC-01:00
    tz="UTC$([[ ${BASH_REMATCH[1]} == + ]] && echo - || echo +)${BASH_REMATCH[2]}:${BASH_REMATCH[3]}"
  else
    tz="${TZ:-}"
  fi
  TZ="$tz" date -d "-${WINDOW_HOURS} hours" +%Y-%m-%dT%H:%M:%S
}

wanted_ips() {
  local files since
  mapfile -t files < <(log_files)
  ((${#files[@]} > 0)) || return 0
  since="$(window_start "${files[-1]}")"
  grep -hE '\] POST +200 +[0-9]+ms +/inform$' "${files[@]}" \
    | sed -nE 's/^\[([0-9T:-]{19})[^]]*\] \[ *([0-9.]+) -> .*/\1 \2/p' \
    | awk -v since="$since" '$1 >= since { print $2 }' \
    | grep -E "$IPV4_RE" \
    | sort -u || true
}

current_ips() {
  nft list set $NFT_TABLE $NFT_SET \
    | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' \
    | sort -u || true
}

main() {
  if ! nft list table $NFT_TABLE >/dev/null 2>&1; then
    log "Table $NFT_TABLE missing – is uos-syslog-firewall.service running?"
    exit 1
  fi

  local wanted current
  wanted="$(wanted_ips)"
  current="$(current_ips)"

  # Safety net: never shrink to an empty set (e.g. log just rotated or empty).
  if [[ -z "$wanted" ]]; then
    [[ -n "$current" ]] && log "WARNING: no /inform senders in the last ${WINDOW_HOURS}h – set unchanged"
    exit 0
  fi

  [[ "$wanted" == "$current" ]] && exit 0

  # Replace atomically: flush + add in one transaction, no gap.
  nft -f - <<EOF
flush set $NFT_TABLE $NFT_SET
add element $NFT_TABLE $NFT_SET { $(paste -sd, <<<"$wanted") }
EOF
  log "Set updated: $(paste -sd' ' <<<"$wanted") (before: $(paste -sd' ' <<<"${current:-empty}"))"
}

main "$@"
