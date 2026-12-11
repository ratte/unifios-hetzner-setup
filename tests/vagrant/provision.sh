#!/usr/bin/env bash
# Runs the rendered cloud-init user_data inside the Vagrant VM (NoCloud seed),
# all stages in order, like a first boot on Hetzner.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

command -v cloud-init >/dev/null || { apt-get update -qq; apt-get install -y -qq cloud-init; }

seed=/var/lib/cloud/seed/nocloud
mkdir -p "$seed"
install -m 0600 /tmp/user-data "$seed/user-data"
printf 'instance-id: uos-test-%s\nlocal-hostname: unifi\n' "$(date +%s)" > "$seed/meta-data"
# NoCloud only; leave the Vagrant network configuration alone.
printf 'datasource_list: [ NoCloud, None ]\nnetwork: {config: disabled}\n' > /etc/cloud/cloud.cfg.d/99-uos-test.cfg

cloud-init clean --logs
cloud-init init --local
cloud-init init
cloud-init modules --mode=config
# The final stage runs uos-bootstrap (10–15 min). It moves SSH to port 2222 and
# allows only the test admin, which ends Vagrant's own SSH access.
cloud-init modules --mode=final
cloud-init status --long || true
