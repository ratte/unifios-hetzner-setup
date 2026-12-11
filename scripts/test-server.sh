#!/usr/bin/env bash
# Functional test of the running machine: checks on the server (via SSH) and
# from outside (ports, SSH hardening, DNS, inform, web UI certificate).
# Exit code 0 = all mandatory checks passed, 1 = at least one failure.
set -uo pipefail

# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_cmd ssh curl dig nc openssl jq

IP="$(server_ip)"
[[ -n "$IP" ]] || die "No server IP in the state – run './setup.sh deploy' first."
PUBLIC_IP="$(public_ip)"; PUBLIC_IP="${PUBLIC_IP:-$IP}"
FIP_ASSIGNED="$(tf_out floating_ip_assigned)"
DOMAIN="$UOS_DOMAIN"
REPORT="$STATE_DIR/test-report-$(date +%Y%m%d-%H%M%S).txt"

n_pass=0; n_fail=0; n_warn=0
result() { # result STATUS NAME DETAIL
  local status="$1" name="$2" detail="${3:-}" mark
  case "$status" in
    PASS) mark="${C_GRN}PASS${C_RST}"; ((n_pass++)) ;;
    FAIL) mark="${C_RED}FAIL${C_RST}"; ((n_fail++)) ;;
    *)    mark="${C_YLW}WARN${C_RST}"; ((n_warn++)) ;;
  esac
  printf '  [%s] %-46s %s\n' "$mark" "$name" "$detail"
  printf '[%s] %s %s\n' "$status" "$name" "$detail" >> "$REPORT"
}
section() { echo; info "$1"; printf '\n## %s\n' "$1" >> "$REPORT"; }

{
  echo "UniFi OS Hetzner setup – test report $(date -Is)"
  echo "Server: $IP   Device address: $PUBLIC_IP   Domain: $DOMAIN"
} > "$REPORT"

# --- 1. Checks on the server -----------------------------------------------------
section "Checks on the server (SSH as ${ADMIN_USER})"
if remote_out="$(remote 'sudo bash -s' < "$REPO_DIR/scripts/remote-checks.sh" 2>&1)"; then
  while IFS='|' read -r status name detail; do
    [[ "$status" =~ ^(PASS|FAIL|WARN)$ ]] || continue
    result "$status" "$name" "$detail"
  done <<<"$remote_out"
else
  result FAIL "SSH connection as ${ADMIN_USER}" "$(tail -n1 <<<"$remote_out")"
fi

# --- 2. From outside --------------------------------------------------------------
section "Checks from outside"

SSH_P="$(server_ssh_port)"
UI_PUBLIC=false
remote "sudo grep -q '^UI_PUBLIC=\"true\"' /etc/uos-setup/settings.env" 2>/dev/null && UI_PUBLIC=true
# Port 80 only listens while certbot issues a certificate (ufw rule: checked on the server).
open_ports=("$SSH_P" 8080)
if [[ "$UI_PUBLIC" == "true" ]]; then
  open_ports+=("$UOS_UI_PORT")
elif nc -z -w 3 "$IP" "$UOS_UI_PORT" 2>/dev/null; then
  result FAIL "Web UI closed until the wizard is done" "port $UOS_UI_PORT open!"
else
  result PASS "Web UI closed until the wizard is done" "./setup.sh wizard"
fi
for port in "${open_ports[@]}"; do
  if nc -z -w 5 "$IP" "$port" 2>/dev/null; then result PASS "TCP port $port reachable"
  else result FAIL "TCP port $port reachable"; fi
done

# Ports that UniFi OS uses internally or that are optional and disabled.
closed_ports=(443 8443 8843 9543 5671 11084 27117 28082)
[[ "$SSH_P" != 22 ]] && closed_ports=(22 "${closed_ports[@]}")
[[ "${ENABLE_GUEST_PORTAL:-false}" != "true" ]] && closed_ports+=(8444 8880 8881 8882)
[[ "${ENABLE_SPEEDTEST:-false}" != "true" ]] && closed_ports+=(6789)
for port in "${closed_ports[@]}"; do
  if nc -z -w 3 "$IP" "$port" 2>/dev/null; then result FAIL "Port $port closed" "open!"
  else result PASS "Port $port closed"; fi
done

# The two negative SSH tests below are failed logins on purpose. Exempt our own
# address (as the server sees it) from fail2ban meanwhile, otherwise running the
# test twice within 10 minutes bans the admin for an hour.
client_ip="$(remote 'echo "${SSH_CONNECTION%% *}"' 2>/dev/null || true)"
[[ -n "$client_ip" ]] && remote "sudo fail2ban-client set sshd addignoreip $client_ip" >/dev/null 2>&1

ssh_opts
root_out="$(ssh "${SSH_OPTS[@]}" "root@$IP" true 2>&1)" \
  && result FAIL "SSH as root rejected" "login possible!" \
  || result PASS "SSH as root rejected" "$(tail -n1 <<<"$root_out" | cut -c1-60)"

pw_out="$(ssh "${SSH_OPTS[@]}" -o PubkeyAuthentication=no \
  -o PreferredAuthentications=password,keyboard-interactive \
  "${ADMIN_USER}@$IP" true 2>&1)"
if grep -q 'Permission denied (publickey)' <<<"$pw_out"; then
  result PASS "SSH offers public key login only"
else
  result FAIL "SSH offers public key login only" "$(tail -n1 <<<"$pw_out" | cut -c1-60)"
fi
if [[ -n "$client_ip" ]]; then
  sleep 3   # let fail2ban process (and ignore) the journal lines first
  remote "sudo fail2ban-client set sshd delignoreip $client_ip" >/dev/null 2>&1 \
    || warn "Could not remove $client_ip from the fail2ban ignore list"
fi

# Inform endpoint (devices): any HTTP answer counts, unknown devices get 4xx.
code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://$IP:8080/inform" || echo 000)"
[[ "$code" != 000 ]] && result PASS "Inform endpoint on the server IP" "HTTP $code" \
  || result FAIL "Inform endpoint on the server IP" "no answer"

# DNS and Floating IP
a_records="$(resolve_a "$DOMAIN" | xargs)"
if grep -qw -- "$PUBLIC_IP" <<<"$a_records"; then
  result PASS "DNS A $DOMAIN → $PUBLIC_IP"
else
  result WARN "DNS A $DOMAIN → $PUBLIC_IP" "found: ${a_records:-nothing} (expected before a cut-over)"
fi
if [[ -n "${FLOATING_IP:-}" ]]; then
  if [[ "$FIP_ASSIGNED" == "true" ]]; then
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://$FLOATING_IP:8080/inform" || echo 000)"
    [[ "$code" != 000 ]] && result PASS "Inform endpoint on the Floating IP" "HTTP $code" \
      || result FAIL "Inform endpoint on the Floating IP" "no answer"
  else
    result WARN "Floating IP $FLOATING_IP" "not assigned to this server (./setup.sh cutover)"
  fi
fi

# Web UI certificate (via the address the domain resolves to, if it is ours)
if [[ "$UI_PUBLIC" == "true" ]] && grep -qw -- "$PUBLIC_IP" <<<"$a_records"; then
  if curl -fsS -o /dev/null --max-time 15 "https://$DOMAIN:$UOS_UI_PORT/"; then
    enddate="$(echo | timeout 15 openssl s_client -connect "$PUBLIC_IP:$UOS_UI_PORT" -servername "$DOMAIN" 2>/dev/null \
      | openssl x509 -noout -enddate 2>/dev/null | sed 's/^notAfter=//')"
    result PASS "Web UI with valid certificate" "valid until $enddate"
  else
    result WARN "Web UI with valid certificate" "not trusted yet – ./setup.sh cert"
  fi
fi

# --- Summary ---------------------------------------------------------------------
echo
summary="Result: ${n_pass} passed, ${n_fail} failed, ${n_warn} warnings"
printf '\n%s\n' "$summary" >> "$REPORT"
if (( n_fail == 0 )); then
  info "${C_GRN}${summary}${C_RST}"
else
  info "${C_RED}${summary}${C_RST}"
fi
echo "  Report: $REPORT"
(( n_fail == 0 ))
