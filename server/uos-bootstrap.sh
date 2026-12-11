#!/usr/bin/env bash
# uos-bootstrap – one-time setup on first boot (called by cloud-init).
# Managed by unifios-hetzner-setup. Idempotent: running it again is safe.
set -euo pipefail

LOG=/var/log/uos-bootstrap.log
STATE_DIR=/var/lib/uos-setup
exec > >(tee -a "$LOG") 2>&1

log() { echo "[$(date -Is)] $*"; }

# shellcheck source=/dev/null
source /etc/uos-setup/settings.env
: "${ADMIN_USER:?}" "${UOS_DOMAIN:?}"
mkdir -p "$STATE_DIR"

log "== Start uos-bootstrap"

# --- Swap (UniFi OS Server warns without swap) --------------------------------
if [[ "${SWAP_SIZE_MB:-0}" -gt 0 && ! -f /swapfile ]]; then
  log "Creating ${SWAP_SIZE_MB} MB swap file"
  fallocate -l "${SWAP_SIZE_MB}M" /swapfile
  chmod 600 /swapfile
  mkswap /swapfile >/dev/null
  swapon /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

# --- SSH ---------------------------------------------------------------------
log "Moving SSH to port ${SSH_PORT:-2222}"
# With socket activation /run/sshd does not exist yet, and "sshd -t" needs it.
install -d -m 0755 /run/sshd
sshd -t
# Since 24.04, Ubuntu starts sshd via socket activation (ssh.socket, port 22).
# Switch to the classic ssh.service so that "Port" from sshd_config applies.
systemctl disable --now ssh.socket 2>/dev/null || true
rm -f /etc/systemd/system/ssh.service.d/00-socket.conf /etc/systemd/system/ssh.socket.d/addresses.conf
systemctl daemon-reload
systemctl enable ssh.service
systemctl restart ssh.service

# --- Floating IP -------------------------------------------------------------
if [[ -n "${FLOATING_IP:-}" ]]; then
  log "Configuring Floating IP ${FLOATING_IP} (traffic arrives once it is assigned)"
  # The netplan file must use the same netplan ID as the public interface
  # (on Hetzner "eth0"); otherwise it would define a second, ignored config.
  iface="$(ip -4 route show default | awk '{print $5; exit}')"
  net_file="$(networkctl status "$iface" 2>/dev/null | sed -n 's|.*Network File: .*/10-netplan-\(.*\)\.network$|\1|p')"
  if [[ -n "$net_file" && "$net_file" != "eth0" ]]; then
    log "Public interface uses netplan ID '${net_file}' – adapting 60-floating-ip.yaml"
    sed -i "s|^    eth0:|    ${net_file}:|" /etc/netplan/60-floating-ip.yaml
  fi
  netplan apply
  sleep 2
  grep -q " ${FLOATING_IP}/" <<<"$(ip -4 -o addr show)" \
    || log "WARNING: Floating IP ${FLOATING_IP} is not configured on any interface"
fi

# --- Firewall ----------------------------------------------------------------
log "Setting up the firewall (ufw)"
/usr/local/sbin/uos-firewall

# --- fail2ban ----------------------------------------------------------------
log "Enabling fail2ban"
touch /var/log/fail2ban.log
systemctl enable fail2ban
systemctl restart fail2ban

# --- Automatic security updates ----------------------------------------------
log "Enabling unattended-upgrades"
systemctl enable --now unattended-upgrades

# --- UniFi OS Server ---------------------------------------------------------
log "Installing UniFi OS Server ${UOS_VERSION:-latest}"
/usr/local/sbin/uos-install

# --- Certificate -------------------------------------------------------------
# Only possible once the domain points to this server. Before a migration
# cut-over it still points to the old controller: UniFi OS then keeps its
# self-signed certificate and "./setup.sh cert" requests one later.
log "Requesting the Let's Encrypt certificate (if DNS points here)"
/usr/local/sbin/uos-cert issue || log "No certificate yet – run './setup.sh cert' once DNS points to this server"

# --- Device syslog (5514/udp) ------------------------------------------------
systemctl daemon-reload
if [[ "${ENABLE_REMOTE_SYSLOG:-false}" == "true" ]]; then
  log "Enabling the dynamic syslog allowlist"
  systemctl enable --now uos-syslog-firewall.service
  systemctl enable --now uos-syslog-allowlist.timer
  systemctl enable --now uos-syslog-cleanup.timer
fi

touch "$STATE_DIR/bootstrap-done"
log "== uos-bootstrap finished"
