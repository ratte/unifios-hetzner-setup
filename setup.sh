#!/usr/bin/env bash
# UniFi OS Server on Hetzner Cloud – everything in one script.
#
#   ./setup.sh [deploy]          Requirements, create server, wait, test (default)
#   ./setup.sh requirements      Install local requirements only (requirements.md)
#   ./setup.sh plan              Show planned changes
#   ./setup.sh test              Test the running machine
#   ./setup.sh lint              Static checks (no Hetzner access)
#   ./setup.sh ssh [command]     SSH into the server
#   ./setup.sh admin-access <networks|any>   Restrict SSH (with auto-rollback)
#   ./setup.sh wizard            Setup wizard via SSH tunnel, then open the web UI
#   ./setup.sh open-ui | close-ui  Open/close the web UI 11443 to everyone
#   ./setup.sh cert              Request/deploy the Let's Encrypt certificate
#   ./setup.sh backup [full|unf] Full backup (UniFi OS stopped briefly) or only the autobackups
#   ./setup.sh update [version]  Upgrade UniFi OS Server (default: UOS_VERSION from .env)
#   ./setup.sh cutover           Move the Floating IP (and all devices) to this server
#   ./setup.sh recreate          Rebuild the server (data is lost – run backup first!)
#   ./setup.sh destroy           Delete the server and managed SSH keys
set -euo pipefail

# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/scripts/lib.sh"

usage() { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; }

confirm() { # confirm "question"
  [[ "${AUTO_APPROVE:-false}" == "true" ]] && return 0
  local answer
  read -r -p "$1 [y/N] " answer
  [[ "$answer" =~ ^[yY]$ ]]
}

tf_apply() {
  local args=("$@")
  [[ "${AUTO_APPROVE:-false}" == "true" ]] && args+=(-auto-approve)
  tf apply "${args[@]}"
}

wait_for_ssh() {
  info "Waiting for SSH access as ${ADMIN_USER}@$(server_ip):$(server_ssh_port) (max. 10 min)"
  local deadline=$((SECONDS + 600))
  until remote true 2>/dev/null; do
    (( SECONDS < deadline )) || die "SSH not reachable. Does your local private key match the configured public keys? (SSH_KEY_FILE in .env)"
    sleep 10
  done
  ok "SSH reachable"
}

wait_for_cloud_init() {
  info "Waiting for cloud-init and bootstrap (packages, podman, UniFi OS – takes 10–15 minutes)"
  local deadline=$((SECONDS + 2400)) rc
  while true; do
    rc=0
    remote 'sudo cloud-init status --wait >/dev/null 2>&1; echo "rc=$?"' 2>/dev/null | grep -q '^rc=[02]$' || rc=1
    if (( rc == 0 )) && remote 'test -f /var/lib/uos-setup/bootstrap-done' 2>/dev/null; then
      break
    fi
    if remote 'sudo cloud-init status 2>/dev/null | grep -q "status: error"' 2>/dev/null; then
      warn "cloud-init reports an error. Last lines of the bootstrap log:"
      remote 'sudo tail -n 30 /var/log/uos-bootstrap.log' || true
      die "Details: ./setup.sh ssh 'sudo cloud-init status --long; sudo less /var/log/cloud-init-output.log'"
    fi
    (( SECONDS < deadline )) || die "Timed out waiting for cloud-init."
    sleep 15
  done
  ok "Server set up"
}

# True while a Floating IP is configured but still assigned elsewhere (migration).
migration_pending() {
  [[ -n "${FLOATING_IP:-}" && "$(tf_out floating_ip_assigned)" != "true" ]]
}

wait_for_dns() {
  local ip a deadline
  ip="$(public_ip)"
  deadline=$((SECONDS + ${DNS_WAIT_TIMEOUT:-1800}))
  info "Checking DNS: ${UOS_DOMAIN} must point to ${ip}"
  while true; do
    a="$(resolve_a "$UOS_DOMAIN" | xargs)"
    if [[ "$a" == "$ip" ]]; then
      ok "A record correct: ${UOS_DOMAIN} → ${ip}"
      return 0
    fi
    if (( SECONDS >= deadline )); then
      warn "DNS does not point to the server yet (found: ${a:-nothing}). Run './setup.sh cert' once it does."
      return 1
    fi
    echo "    Please set this record at your DNS provider now (and no AAAA record):"
    echo "      ${UOS_DOMAIN}.   A     ${ip}"
    echo "    Currently: ${a:-no A record}. Checking again in 30s … (abort with Ctrl+C, later './setup.sh cert')"
    sleep 30
  done
}

show_next_steps() {
  echo
  info "Next steps"
  echo "    1. ./setup.sh wizard   – setup wizard via SSH tunnel (port ${UOS_UI_PORT} is still closed)"
  echo "    2. Migration: restore the .unf in the wizard session and recreate the admins"
  echo "       (docs/MIGRATION.md), then ./setup.sh cutover"
  return 0
}

# Setup wizard through an SSH tunnel: port 11443 stays closed to the internet
# until the owner account exists, so nobody else can claim the server.
cmd_wizard() {
  load_env
  [[ -t 0 ]] || die "The setup wizard needs an interactive terminal."
  require_cmd ssh nc
  ssh_opts
  local lp="${WIZARD_LOCAL_PORT:-11443}" pid deadline
  nc -z 127.0.0.1 "$lp" 2>/dev/null && die "Local port ${lp} is in use – set WIZARD_LOCAL_PORT in .env."
  info "Opening an SSH tunnel: https://localhost:${lp} → server 127.0.0.1:${UOS_UI_PORT}"
  ssh "${SSH_OPTS[@]}" -N -o ExitOnForwardFailure=yes \
    -L "127.0.0.1:${lp}:127.0.0.1:${UOS_UI_PORT}" "${ADMIN_USER}@$(server_ip)" &
  pid=$!
  # shellcheck disable=SC2064
  trap "kill $pid 2>/dev/null || true" EXIT
  deadline=$((SECONDS + 30))
  until nc -z 127.0.0.1 "$lp" 2>/dev/null; do
    kill -0 "$pid" 2>/dev/null && (( SECONDS < deadline )) || die "SSH tunnel could not be opened."
    sleep 1
  done
  ok "Tunnel open"
  echo
  echo "    Open https://localhost:${lp} (accept the certificate warning once) and:"
  echo "    1. Setup wizard: \"Proceed Without a UI Account\" for local accounts only."
  echo "       Use a long, unique password – local accounts have no MFA."
  echo "    2. Migration: UniFi Network → Settings → System → Backups → restore the .unf,"
  echo "       then recreate the admins under Admins & Users (docs/MIGRATION.md)."
  echo
  read -r -p "Press Enter when the setup wizard is finished (Ctrl+C = abort, the web UI stays closed) " _
  kill "$pid" 2>/dev/null || true
  trap - EXIT
  ok "Tunnel closed"
  if confirm "Open the web UI (port ${UOS_UI_PORT}) to everyone now?"; then
    cmd_open_ui true
  else
    info "Web UI stays closed. Later: ./setup.sh open-ui   (or use ./setup.sh wizard again)"
  fi
}

ui_public() { remote "sudo grep -q '^UI_PUBLIC=\"true\"' /etc/uos-setup/settings.env" 2>/dev/null; }

cmd_open_ui() { # cmd_open_ui <true|false>
  local action="open-ui"
  [[ "${1:-true}" == true ]] || action="close-ui"
  remote "sudo uos-admin-access ${action}"
  if [[ "$action" == open-ui ]]; then
    ok "Web UI open: https://${UOS_DOMAIN}:${UOS_UI_PORT}"
  else
    ok "Web UI closed (reachable via ./setup.sh wizard only)"
  fi
}

# Ask for the username on the new server (suggestion from .env, default "uadmin").
prompt_admin_user() {
  local user="${ADMIN_USER:-uadmin}" answer
  if [[ "${AUTO_APPROVE:-false}" == "true" || ! -t 0 ]]; then
    info "Server user: ${user}"
  else
    while true; do
      read -r -p "Username on the server [${user}]: " answer
      answer="${answer:-$user}"
      if valid_username "$answer"; then user="$answer"; break; fi
      warn "Invalid: lowercase letters, digits, '_' and '-', max. 32 characters, not root/uosserver."
    done
  fi
  valid_username "$user" || die "Invalid username in .env: ${user}"
  if [[ "$user" != "$(sed -n 's/^ADMIN_USER=//p' "$ENV_FILE" | tail -n1)" ]]; then
    set_env_value ADMIN_USER "$user"
    ok "ADMIN_USER=${user} saved to .env"
  fi
  ADMIN_USER="$user"
  export TF_VAR_admin_user="$user"
}

# Ask for the SSH key source for the new server: GitHub user or own key.
prompt_ssh_keys() {
  if [[ "${AUTO_APPROVE:-false}" == "true" || ! -t 0 ]]; then
    [[ -n "${GITHUB_USER:-}${SSH_PUBLIC_KEY:-}" ]] \
      || die "No SSH key: set GITHUB_USER or SSH_PUBLIC_KEY in .env (or run interactively)."
    [[ -n "${GITHUB_USER:-}" ]] && info "SSH keys from github.com/${GITHUB_USER}.keys"
    [[ -n "${SSH_PUBLIC_KEY:-}" ]] && info "SSH key from .env: $(pubkey_fingerprint "$SSH_PUBLIC_KEY")"
    export_ssh_key_vars
    return
  fi

  local default_choice=1 choice answer count input key keyfile="" default_input
  [[ -n "${SSH_PUBLIC_KEY:-}" && -z "${GITHUB_USER:-}" ]] && default_choice=2
  echo
  info "Where should the server's SSH key come from?"
  echo "    1) Public keys of a GitHub user (github.com/<user>.keys)"
  echo "    2) Your own public key (path to a .pub file or paste the key)"
  while true; do
    read -r -p "Choice [${default_choice}]: " choice
    choice="${choice:-$default_choice}"
    [[ "$choice" == 1 || "$choice" == 2 ]] && break
    warn "Please enter 1 or 2."
  done

  if [[ "$choice" == 1 ]]; then
    while true; do
      read -r -p "GitHub username${GITHUB_USER:+ [${GITHUB_USER}]}: " answer
      answer="${answer:-${GITHUB_USER:-}}"
      if ! valid_github_user "$answer"; then warn "Invalid GitHub username."; continue; fi
      count="$(github_key_count "$answer")"
      if (( count > 0 )); then ok "${count} public key(s) at github.com/${answer}.keys"; break; fi
      warn "No keys found at https://github.com/${answer}.keys."
    done
    GITHUB_USER="$answer"; SSH_PUBLIC_KEY=""
  else
    default_input=""
    if [[ -n "${SSH_PUBLIC_KEY:-}" ]]; then
      default_input="from .env"
    else
      for f in ~/.ssh/id_ed25519.pub ~/.ssh/id_ecdsa.pub ~/.ssh/id_rsa.pub; do
        [[ -f "$f" ]] && { default_input="$f"; break; }
      done
    fi
    while true; do
      read -r -p "Path to a .pub file or paste the key${default_input:+ [${default_input}]}: " input
      input="${input:-$default_input}"
      keyfile=""
      if [[ "$input" == "from .env" ]]; then
        key="$(normalize_pubkey "$SSH_PUBLIC_KEY")"
      else
        input="${input/#\~/$HOME}"
        if [[ -f "$input" ]]; then keyfile="$input"; key="$(normalize_pubkey "$(head -n1 "$input")")"
        else key="$(normalize_pubkey "$input")"; fi
      fi
      if valid_pubkey "$key"; then ok "Key: $(pubkey_fingerprint "$key")"; break; fi
      warn "Not a valid public SSH key (expected e.g. 'ssh-ed25519 AAAA…' or a .pub file)."
    done
    SSH_PUBLIC_KEY="$key"; GITHUB_USER=""
    # Use the matching private key for the connection automatically.
    if [[ -n "$keyfile" && "$keyfile" == *.pub && -f "${keyfile%.pub}" && -z "${SSH_KEY_FILE:-}" ]]; then
      SSH_KEY_FILE="${keyfile%.pub}"
      set_env_value SSH_KEY_FILE "$SSH_KEY_FILE"
      ok "SSH_KEY_FILE=${SSH_KEY_FILE} saved to .env"
    fi
  fi

  set_env_value GITHUB_USER "${GITHUB_USER}"
  set_env_value SSH_PUBLIC_KEY "\"${SSH_PUBLIC_KEY}\""
  ok "SSH key source saved to .env"
  export_ssh_key_vars
}

tf_prepare() {
  ensure_hcloud_token
  info "Initializing OpenTofu"
  tf init -input=false -upgrade >/dev/null
  ok "Providers ready"
}

cmd_cert_remote() {
  info "Requesting/deploying the Let's Encrypt certificate for ${UOS_DOMAIN}"
  remote 'sudo uos-cert issue' && ok "Certificate active"
}

cmd_deploy() {
  if [[ "${SKIP_REQUIREMENTS:-false}" != "true" ]]; then
    bash "$REPO_DIR/scripts/install-requirements.sh"
  fi
  load_env
  require_cmd ssh curl dig nc jq openssl
  tf_prepare
  if [[ -z "$(server_id)" ]]; then
    prompt_admin_user
    prompt_ssh_keys
  else
    info "Existing server, user: ${ADMIN_USER}"
    [[ -n "${GITHUB_USER:-}${SSH_PUBLIC_KEY:-}" ]] || prompt_ssh_keys
  fi
  check_local_ssh_key
  info "Creating/updating infrastructure"
  tf_apply -input=false
  ok "Server: $(server_ip) / $(server_ip6)"

  wait_for_ssh
  wait_for_cloud_init

  if migration_pending; then
    info "Migration mode: Floating IP ${FLOATING_IP} still points to the old controller"
    echo "    The certificate is requested during './setup.sh cutover'."
  elif wait_for_dns; then
    cmd_cert_remote || warn "Certificate not ready yet – './setup.sh cert' later."
  fi

  if ui_public; then
    ok "Web UI already public (setup wizard done)"
  elif [[ -t 0 ]]; then
    cmd_wizard
  else
    show_next_steps
  fi
  echo
  info "Functional test"
  local test_rc=0
  bash "$REPO_DIR/scripts/test-server.sh" || test_rc=$?
  echo
  info "Done. SSH: ./setup.sh ssh   |   Web UI: https://${UOS_DOMAIN}:${UOS_UI_PORT}"
  return "$test_rc"
}

# Restrict SSH to networks, verified with a new connection.
cmd_admin_access() {
  load_env
  local nets="${*:-}"
  [[ -n "$nets" ]] || die "Usage: ./setup.sh admin-access \"203.0.113.10/32 [more]\" | any"
  warn "SSH will be restricted to these networks: ${nets}"
  local myip
  myip="$(my_public_ipv4)"
  [[ -n "$myip" ]] && echo "    Your current public IPv4: ${myip}"
  confirm "Continue?" || die "Aborted."
  remote "sudo uos-admin-access set $(printf '%q' "$nets")"
  sleep 3
  info "Checking access with a new connection"
  if remote 'sudo uos-admin-access confirm'; then
    ok "New rules confirmed"
  else
    die "No access with the new rules – they will be rolled back automatically in ~3 minutes."
  fi
  set_env_value ADMIN_ALLOWED_CIDRS "\"${nets}\""
  ok "ADMIN_ALLOWED_CIDRS updated in .env (used if the server is recreated)"
}

cmd_backup() {
  local mode="${1:-full}" dir="$STATE_DIR/backups" file
  load_env
  mkdir -p "$dir"
  chmod 700 "$dir"
  umask 077
  case "$mode" in
    full)
      file="$dir/uos-full-$(date +%Y%m%d-%H%M%S).tar.gz"
      warn "UniFi OS is stopped during the backup (a few minutes). Devices keep working."
      confirm "Continue?" || die "Aborted."
      info "Full backup (container volumes, settings, certificates)"
      # Runs as root (settings.env is readable by root only); stdout is the archive.
      remote 'sudo bash -s' > "$file" <<'REMOTE' || { rm -f "$file"; die "Backup failed"; }
source /etc/uos-setup/settings.env
paths=()
for p in "${UOS_VOLUMES#/}" etc/uos-setup etc/letsencrypt var/lib/uos-setup; do
  [[ -e "/$p" ]] && paths+=("$p")
done
systemctl stop uosserver
tar --numeric-owner -czf - -C / "${paths[@]}"
rc=$?
systemctl start uosserver
# tar exit code 1 = "file changed while reading" (harmless)
(( rc <= 1 ))
REMOTE
      ;;
    unf)
      file="$dir/uos-autobackups-$(date +%Y%m%d-%H%M%S).tar"
      info "Copying the autobackups (UniFi Network .unf, UniFi OS system backups)"
      remote 'sudo bash -s' > "$file" <<'REMOTE' || { rm -f "$file"; die "Backup failed"; }
set -o pipefail
source /etc/uos-setup/settings.env
# UniFi Network autobackups (.unf) and UniFi OS system backups (incl. admin accounts)
cd / && find "${UOS_VOLUMES#/}" \( -path "*/unifi/data/backup/autobackup/*.unf" -o -path "*/unifi-core/backups/*" \) -type f -print0 \
  | tar --null -cf - -T -
REMOTE
      [[ -n "$(tar -tf "$file")" ]] || warn "No backups found yet – enable automatic backups in UniFi Network / UniFi OS."
      ;;
    *) die "Usage: ./setup.sh backup [full|unf]" ;;
  esac
  chmod 600 "$file"
  ok "Backup: $file ($(du -h "$file" | cut -f1)) – contains secrets, store it safely"
}

cmd_update() {
  load_env
  local version="${1:-${UOS_VERSION:-latest}}"
  [[ "$version" == latest || "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Invalid version: $version"
  warn "Read the release notes first: https://community.ui.com/releases (UniFi OS Server)"
  confirm "Create a full backup first?" && cmd_backup full
  info "Upgrading UniFi OS Server to ${version}"
  remote "sudo uos-install $(printf '%q' "$version")"
  ok "Update finished – test: ./setup.sh test"
  if [[ "$version" != latest && "$version" != "${UOS_VERSION:-}" ]]; then
    warn "Set UOS_VERSION=${version} in .env so that a rebuild installs the same version."
  fi
}

cmd_cutover() {
  load_env
  [[ -n "${FLOATING_IP:-}" ]] || die "FLOATING_IP is not set in .env – nothing to move."
  if [[ "$(tf_out floating_ip_assigned)" == "true" ]]; then
    ok "Floating IP ${FLOATING_IP} is already assigned to this server."
    return 0
  fi
  warn "The Floating IP ${FLOATING_IP} will be moved to this server ($(server_ip))."
  echo "    All devices that inform to it will talk to the new UniFi OS Server from now on."
  echo "    Rollback: Hetzner Console → Floating IPs → ${FLOATING_IP} → assign to the old server"
  echo "              and set FLOATING_IP_ASSIGN=false in .env. Details: docs/MIGRATION.md"
  confirm "Backup restored and new controller checked? Move the IP now?" || die "Aborted."
  tf_prepare
  set_env_value FLOATING_IP_ASSIGN true
  export TF_VAR_floating_ip_assign=true
  tf_apply -input=false
  ok "Floating IP assigned"
  info "Waiting for the inform endpoint on ${FLOATING_IP}"
  local deadline=$((SECONDS + 120))
  until curl -s -o /dev/null --max-time 5 "http://${FLOATING_IP}:8080/inform"; do
    if (( SECONDS >= deadline )); then warn "No answer on ${FLOATING_IP}:8080 yet"; break; fi
    sleep 5
  done
  cmd_cert_remote || warn "Certificate failed – './setup.sh cert' later."
  bash "$REPO_DIR/scripts/test-server.sh" || true
  echo
  info "Watch the devices in UniFi Network (Devices) – they reconnect within a few minutes."
}

cmd_recreate() {
  load_env
  warn "The server will be deleted and recreated. All UniFi data will be lost!"
  [[ "$(tf_out floating_ip_assigned)" == "true" ]] && warn "Devices on the Floating IP are offline until the restore is done."
  confirm "Really rebuild?" || die "Aborted."
  tf_prepare
  prompt_admin_user
  prompt_ssh_keys
  check_local_ssh_key
  tf_apply -input=false -replace=hcloud_server.uos
  SKIP_REQUIREMENTS=true cmd_deploy
}

cmd_destroy() {
  load_env
  warn "Server $(server_ip 2>/dev/null || echo '?') and all managed SSH keys will be deleted."
  [[ "$(tf_out floating_ip_assigned)" == "true" ]] && warn "The Floating IP ${FLOATING_IP} is unassigned (kept in the project) – devices go offline."
  confirm "Really delete?" || die "Aborted."
  tf_prepare
  local args=(-input=false)
  [[ "${AUTO_APPROVE:-false}" == "true" ]] && args+=(-auto-approve)
  tf destroy "${args[@]}"
  set_env_value FLOATING_IP_ASSIGN false
  ok "Deleted"
}

main() {
  local cmd="${1:-deploy}"
  [[ $# -gt 0 ]] && shift
  case "$cmd" in
    deploy)        cmd_deploy ;;
    requirements)  bash "$REPO_DIR/scripts/install-requirements.sh" ;;
    plan)          load_env; tf_prepare; tf plan -input=false ;;
    test)          bash "$REPO_DIR/scripts/test-server.sh" ;;
    lint)          bash "$REPO_DIR/scripts/lint.sh" ;;
    ssh)           load_env; ssh_opts; exec ssh "${SSH_OPTS[@]/BatchMode=yes/BatchMode=no}" "${ADMIN_USER}@$(server_ip)" "$@" ;;
    admin-access)  cmd_admin_access "$@" ;;
    wizard)        cmd_wizard ;;
    open-ui)       load_env; cmd_open_ui true ;;
    close-ui)      load_env; cmd_open_ui false ;;
    cert)          load_env; cmd_cert_remote ;;
    backup)        cmd_backup "$@" ;;
    update)        cmd_update "$@" ;;
    cutover)       cmd_cutover ;;
    recreate)      cmd_recreate ;;
    destroy)       cmd_destroy ;;
    -h|--help|help) usage ;;
    *)             usage; exit 2 ;;
  esac
}

main "$@"
