#!/usr/bin/env bash
# Checks ON the server. Run by test-server.sh via "sudo bash -s".
# Output format per line: STATUS|check|detail   (STATUS = PASS, FAIL or WARN)
set -uo pipefail

pass() { printf 'PASS|%s|%s\n' "$1" "${2:-}"; }
fail() { printf 'FAIL|%s|%s\n' "$1" "${2:-}"; }
warn() { printf 'WARN|%s|%s\n' "$1" "${2:-}"; }
check() { # check "<name>" <command...>
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then pass "$name"; else fail "$name"; fi
}
version_ge() { [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1)" == "$2" ]]; }

# shellcheck source=/dev/null
source /etc/uos-setup/settings.env 2>/dev/null || true
SSH_PORT="${SSH_PORT:-2222}"
UOS_VOLUMES="${UOS_VOLUMES:-/home/uosserver/.local/share/containers/storage/volumes}"

# --- Base system ---------------------------------------------------------------
ci_status="$(cloud-init status 2>/dev/null | awk '/^status:/ {print $2}')"
case "$ci_status" in
  done)     pass "cloud-init finished" "$ci_status" ;;
  degraded) warn "cloud-init finished with warnings" "cloud-init status --long" ;;
  *)        fail "cloud-init finished" "status=${ci_status:-unknown}" ;;
esac
check "Bootstrap finished" test -f /var/lib/uos-setup/bootstrap-done
. /etc/os-release && pass "Operating system" "$PRETTY_NAME"

failed_units="$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | xargs)"
if [[ -z "$failed_units" ]]; then pass "No failed systemd units"
else warn "Failed systemd units" "$failed_units"; fi

disk_used="$(df --output=pcent / | tail -n1 | tr -dc '0-9')"
if (( disk_used < 85 )); then pass "Disk space /" "${disk_used}% used"
else warn "Disk space /" "${disk_used}% used"; fi
home_free="$(df --output=avail -BG /home | tail -n1 | tr -dc '0-9')"
if (( home_free >= 15 )); then pass "Free space /home (updates need 15 GB)" "${home_free} GB"
else warn "Free space /home (updates need 15 GB)" "${home_free} GB"; fi

if [[ "$(swapon --noheadings --show=NAME 2>/dev/null | wc -l)" -gt 0 ]]; then pass "Swap active" "$(free -h | awk '/^Swap:/ {print $2}')"
else warn "Swap active" "no swap"; fi

if [[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" == "yes" ]]; then
  pass "Time sync (NTP)"
else
  warn "Time sync (NTP)" "not synchronized yet"
fi

# --- SSH hardening -------------------------------------------------------------
sshd_cfg="$(sshd -T 2>/dev/null)"
grep -qx "port ${SSH_PORT}" <<<"$sshd_cfg" && pass "SSH: Port ${SSH_PORT}" || fail "SSH: Port ${SSH_PORT}" "$(grep '^port ' <<<"$sshd_cfg" | xargs)"
grep -qx 'port 22' <<<"$sshd_cfg" && [[ "$SSH_PORT" != 22 ]] && fail "SSH: port 22 disabled" || pass "SSH: port 22 disabled"
grep -qx 'permitrootlogin no' <<<"$sshd_cfg" && pass "SSH: root login disabled" || fail "SSH: root login disabled"
grep -qx 'passwordauthentication no' <<<"$sshd_cfg" && pass "SSH: password login disabled" || fail "SSH: password login disabled"
grep -qx 'kbdinteractiveauthentication no' <<<"$sshd_cfg" && pass "SSH: keyboard-interactive disabled" || fail "SSH: keyboard-interactive disabled"
check "SSH service active" systemctl is-active --quiet ssh
if [[ "$SSH_PORT" != 22 ]] && systemctl is-active --quiet ssh.socket; then
  fail "ssh.socket disabled" "socket activation still listens on port 22"
else
  pass "ssh.socket disabled"
fi

# --- Firewall (ufw) ------------------------------------------------------------
ufw_status="$(ufw status verbose 2>/dev/null)"
grep -q '^Status: active' <<<"$ufw_status" && pass "ufw active" || fail "ufw active"
grep -q 'deny (incoming)' <<<"$ufw_status" && pass "ufw: incoming blocked by default" || fail "ufw: incoming blocked by default"
rules=("${SSH_PORT}/tcp" "8080/tcp" "3478/udp" "80/tcp")
[[ "${UI_PUBLIC:-false}" == "true" ]] && rules+=("11443/tcp")
[[ "${ENABLE_REMOTE_SYSLOG:-false}" == "true" ]] && rules+=("5514/udp")
[[ "${ENABLE_GUEST_PORTAL:-false}" == "true" ]] && rules+=("8444/tcp" "8880:8882/tcp")
[[ "${ENABLE_SPEEDTEST:-false}" == "true" ]] && rules+=("6789/tcp")
for rule in "${rules[@]}"; do
  if grep -Eq "^${rule}[[:space:]].*ALLOW IN" <<<"$ufw_status"; then
    pass "ufw rule ${rule}"
  else
    fail "ufw rule ${rule}"
  fi
done
pass "Admin networks (SSH)" "${ADMIN_CIDRS:-?}"
if [[ "${UI_PUBLIC:-false}" == "true" ]]; then pass "Web UI public (setup wizard done)"
else warn "Web UI public" "closed until the setup wizard is done – ./setup.sh wizard"; fi

# --- Device syslog allowlist ---------------------------------------------------
if [[ "${ENABLE_REMOTE_SYSLOG:-false}" == "true" ]]; then
  check "nftables table inet uos_syslog" nft list table inet uos_syslog
  check "Allowlist timer active" systemctl is-active --quiet uos-syslog-allowlist.timer
  check "Syslog cleanup timer active" systemctl is-active --quiet uos-syslog-cleanup.timer
  n_ips="$(nft list set inet uos_syslog allowed_v4 2>/dev/null | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | sort -u | wc -l)"
  if (( n_ips > 0 )); then pass "Syslog allowlist filled" "${n_ips} device IP(s)"
  else warn "Syslog allowlist filled" "empty – no adopted device has informed yet"; fi
fi

# --- fail2ban ------------------------------------------------------------------
check "fail2ban active" systemctl is-active --quiet fail2ban
check "fail2ban responds" fail2ban-client ping
jails="$(fail2ban-client status 2>/dev/null | sed -n 's/.*Jail list:[[:space:]]*//p')"
[[ "$jails" == *sshd* ]] && pass "fail2ban jail sshd" "$jails" || fail "fail2ban jail sshd" "${jails:-none}"
[[ "$jails" == *recidive* ]] && pass "fail2ban jail recidive" || fail "fail2ban jail recidive"

# --- Automatic updates ---------------------------------------------------------
check "unattended-upgrades active" systemctl is-active --quiet unattended-upgrades
apt_cfg="$(apt-config dump 2>/dev/null)"   # no pipe into grep -q: SIGPIPE + pipefail
grep -q 'APT::Periodic::Unattended-Upgrade "1"' <<<"$apt_cfg" \
  && pass "Automatic security updates enabled" \
  || fail "Automatic security updates enabled"

# --- UniFi OS Server -----------------------------------------------------------
podman_v="$(podman --version 2>/dev/null | awk '{print $3}')"
if [[ -n "$podman_v" ]] && version_ge "$podman_v" 4.9.3; then pass "podman >= 4.9.3" "$podman_v"
else fail "podman >= 4.9.3" "${podman_v:-missing}"; fi
check "uosserver service active" systemctl is-active --quiet uosserver
installed="$(cat /var/lib/uos-setup/installed-version 2>/dev/null || echo unknown)"
pass "Installed UniFi OS Server" "$installed"
code="$(curl -ks -o /dev/null -w '%{http_code}' --max-time 10 https://127.0.0.1:11443/ || echo 000)"
[[ "$code" =~ ^(200|30[1278])$ ]] && pass "UniFi OS web UI internal (:11443)" "HTTP $code" \
  || fail "UniFi OS web UI internal (:11443)" "HTTP $code"
code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 http://127.0.0.1:8080/inform || echo 000)"
[[ "$code" != 000 ]] && pass "Inform endpoint internal (:8080)" "HTTP $code" \
  || fail "Inform endpoint internal (:8080)" "no answer"

crt="${UOS_VOLUMES}/uosserver_data/_data/unifi-core/config/unifi-core.crt"
if [[ -s "$crt" ]]; then
  issuer="$(openssl x509 -noout -issuer -in "$crt" 2>/dev/null | sed 's/^issuer=//')"
  if openssl x509 -noout -checkend $((14 * 86400)) -in "$crt" >/dev/null 2>&1; then
    days_ok=true
  else
    days_ok=false
  fi
  if [[ -s "/etc/letsencrypt/live/${UOS_DOMAIN:-none}/fullchain.pem" ]]; then
    [[ "$days_ok" == true ]] && pass "UniFi OS certificate (Let's Encrypt)" "$(cut -c1-50 <<<"$issuer")" \
      || fail "UniFi OS certificate (Let's Encrypt)" "expires within 14 days"
    check "certbot renewal timer active" systemctl is-active --quiet certbot.timer
  else
    warn "UniFi OS certificate" "self-signed – './setup.sh cert' once DNS points here"
  fi
else
  warn "UniFi OS certificate" "unifi-core.crt not found"
fi

# --- Floating IP ---------------------------------------------------------------
if [[ -n "${FLOATING_IP:-}" ]]; then
  grep -q " ${FLOATING_IP}/" <<<"$(ip -4 -o addr show)" && pass "Floating IP configured" "$FLOATING_IP" \
    || fail "Floating IP configured" "$FLOATING_IP not on any interface"
fi

# --- Listening ports -----------------------------------------------------------
listening="$(ss -Hlntu 2>/dev/null)"
ports=("tcp:${SSH_PORT}" tcp:11443 tcp:8080 udp:3478)
[[ "${ENABLE_REMOTE_SYSLOG:-false}" == "true" ]] && ports+=(udp:5514)
for p in "${ports[@]}"; do
  proto="${p%%:*}"; port="${p##*:}"
  if awk -v pr="$proto" -v po="$port" '$1==pr && $5 ~ (":" po "$") {f=1} END {exit !f}' <<<"$listening"; then
    pass "Port ${port}/${proto} listening"
  else
    fail "Port ${port}/${proto} listening"
  fi
done
exit 0
