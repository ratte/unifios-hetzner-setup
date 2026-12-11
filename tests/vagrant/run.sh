#!/usr/bin/env bash
# Local dress rehearsal in Vagrant/VirtualBox – no Hetzner account needed.
#
#   tests/vagrant/run.sh up        render user_data, create VM, run cloud-init + bootstrap
#   tests/vagrant/run.sh test      ./setup.sh test against the VM
#   tests/vagrant/run.sh setup …   any ./setup.sh command against the VM (ssh, wizard, open-ui, backup, …)
#   tests/vagrant/run.sh destroy   delete the VM and the test key
#
# setup.sh talks to the VM through a stub "tofu" that only answers "output -json"
# with the VM's address, so everything except the Hetzner API calls is the real code.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
WORK="$HERE/.work"
VM_IP="${UOS_TEST_IP:-192.168.56.50}"
export UOS_TEST_IP="$VM_IP"

prepare_env() {
  mkdir -p "$WORK/bin"
  chmod 700 "$WORK"
  cat > "$WORK/bin/tofu" <<STUB
#!/usr/bin/env bash
# Stub for tests: only "output -json" is answered (VM address instead of Hetzner).
case " \$* " in
  *" output -json "*)
    cat <<JSON
{"server_id":{"value":"vagrant-test"},"ipv4":{"value":"$VM_IP"},"ipv6":{"value":"fd00::50"},
 "admin_user":{"value":"uadmin"},"ssh_port":{"value":2222},"public_ip":{"value":"$VM_IP"},
 "floating_ip":{"value":"192.0.2.10"},"floating_ip_assigned":{"value":false},
 "uos_domain":{"value":"unifi.example.com"}}
JSON
    ;;
  *) echo "tofu stub: '\$*' is not available in the Vagrant test" >&2; exit 1 ;;
esac
STUB
  chmod +x "$WORK/bin/tofu"
  cat > "$WORK/.env" <<ENV
HCLOUD_TOKEN=
UOS_DOMAIN=unifi.example.com
LETSENCRYPT_EMAIL=admin@example.com
ADMIN_USER=uadmin
SSH_PORT=2222
SSH_KEY_FILE=$WORK/id_ed25519
SSH_PUBLIC_KEY="$(cat "$WORK/id_ed25519.pub")"
ADMIN_ALLOWED_CIDRS=any
FLOATING_IP=192.0.2.10
FLOATING_IP_ASSIGN=false
ENABLE_REMOTE_SYSLOG=true
ENV
  chmod 600 "$WORK/.env"
}

run_setup() {
  prepare_env
  ENV_FILE="$WORK/.env" PATH="$WORK/bin:$PATH" "$REPO/setup.sh" "$@"
}

cmd_up() {
  mkdir -p "$WORK"
  chmod 700 "$WORK"
  [[ -f "$WORK/id_ed25519" ]] || ssh-keygen -q -t ed25519 -N '' -C uos-vagrant-test -f "$WORK/id_ed25519"
  echo "==> Rendering user_data (terraform/modules/cloud-init)"
  tofu -chdir="$HERE" init -input=false >/dev/null
  tofu -chdir="$HERE" apply -input=false -auto-approve -state="$WORK/render.tfstate" \
    -var "ssh_key=$(cat "$WORK/id_ed25519.pub")" >/dev/null
  tofu -chdir="$HERE" output -state="$WORK/render.tfstate" -raw user_data > "$WORK/user-data"
  echo "    $(wc -c < "$WORK/user-data") bytes"
  echo "==> Creating the VM and running cloud-init (15–25 min)"
  (cd "$HERE" && vagrant up --provision)
  # A new VM has new host keys.
  rm -f "$REPO/.state/known_hosts_vagrant-test"
  echo "==> Done. Next: $0 test"
}

cmd_destroy() {
  (cd "$HERE" && vagrant destroy -f)
  rm -rf "$WORK" "$HERE/.terraform" "$HERE/.terraform.lock.hcl" "$REPO/.state/known_hosts_vagrant-test"
}

case "${1:-}" in
  up)      cmd_up ;;
  test)    run_setup test ;;
  setup)   shift; run_setup "$@" ;;
  destroy) cmd_destroy ;;
  *)       sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
