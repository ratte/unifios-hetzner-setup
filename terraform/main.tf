###############################################################################
# SSH keys: GitHub user (optional) and/or keys given directly
###############################################################################

data "http" "github_keys" {
  count = var.github_user == "" ? 0 : 1
  url   = "https://github.com/${var.github_user}.keys"

  lifecycle {
    postcondition {
      condition     = self.status_code == 200 && length(trimspace(self.response_body)) > 0
      error_message = "No public SSH keys found at https://github.com/${var.github_user}.keys."
    }
  }
}

# All keys in the Hetzner project. Hetzner forbids duplicate keys, so existing
# keys (not managed by this setup) are reused.
data "hcloud_ssh_keys" "all" {}

locals {
  managed_label = "unifios-hetzner-setup"

  github_keys = flatten([
    for d in data.http.github_keys : [
      for line in split("\n", replace(trimspace(d.response_body), "\r", "")) :
      trimspace(line) if length(trimspace(line)) > 0
    ]
  ])

  all_keys = concat(local.github_keys, [for k in var.ssh_public_keys : trimspace(k)])

  # Normalized to "<type> <base64>" (without comment); duplicates merged.
  keys_grouped = {
    for k in local.all_keys : join(" ", slice(split(" ", k), 0, 2)) => k...
  }
  keys_by_norm = { for norm, ks in local.keys_grouped : norm => ks[0] }

  existing_unmanaged_keys = {
    for k in data.hcloud_ssh_keys.all.ssh_keys :
    join(" ", slice(split(" ", trimspace(k.public_key)), 0, 2)) => tostring(k.id)
    if try(k.labels["managed-by"], "") != local.managed_label
  }

  keys_to_create = {
    for norm, full in local.keys_by_norm : norm => full
    if !contains(keys(local.existing_unmanaged_keys), norm)
  }

  reused_key_ids = [
    for norm, id in local.existing_unmanaged_keys : id
    if contains(keys(local.keys_by_norm), norm)
  ]
}

resource "hcloud_ssh_key" "managed" {
  for_each = local.keys_to_create

  name       = "${var.server_name}-key-${substr(sha256(each.key), 0, 10)}"
  public_key = each.value
  labels = {
    "managed-by" = local.managed_label
  }
}

locals {
  server_ssh_key_ids = concat(
    [for k in hcloud_ssh_key.managed : tostring(k.id)],
    local.reused_key_ids,
  )
}

###############################################################################
# cloud-init (rendered by a provider-free module, also used by tests/render)
###############################################################################

module "cloud_init" {
  source = "./modules/cloud-init"

  hostname              = var.server_name
  timezone              = var.timezone
  admin_user            = var.admin_user
  ssh_keys              = values(local.keys_by_norm)
  ssh_port              = var.ssh_port
  admin_cidrs           = var.admin_allowed_cidrs
  ui_cidrs              = var.ui_allowed_cidrs
  uos_domain            = var.uos_domain
  letsencrypt_email     = var.letsencrypt_email
  uos_version           = var.uos_version
  enable_remote_syslog  = var.enable_remote_syslog
  syslog_retention_days = var.syslog_retention_days
  enable_guest_portal   = var.enable_guest_portal
  enable_speedtest      = var.enable_speedtest
  floating_ip           = var.floating_ip
  swap_size_mb          = var.swap_size_mb
  auto_reboot_time      = var.auto_reboot_time
}

###############################################################################
# Server
###############################################################################

resource "hcloud_server" "uos" {
  name               = var.server_name
  server_type        = var.server_type
  location           = var.location
  image              = var.image
  ssh_keys           = local.server_ssh_key_ids
  user_data          = module.cloud_init.user_data
  delete_protection  = var.protection
  rebuild_protection = var.protection

  public_net {
    ipv4_enabled = true
    ipv6_enabled = true
  }

  labels = {
    "managed-by" = local.managed_label
    "role"       = "unifi-os-server"
  }

  lifecycle {
    # Changes to keys/cloud-init only apply when the server is recreated (./setup.sh recreate).
    ignore_changes = [ssh_keys, user_data, image]

    precondition {
      condition     = length(local.keys_by_norm) > 0
      error_message = "No SSH key given: set github_user or ssh_public_keys (./setup.sh asks for it)."
    }

    precondition {
      condition     = length(local.server_ssh_key_ids) > 0
      error_message = "No SSH key is available for the server."
    }

    precondition {
      condition     = length(module.cloud_init.user_data) <= 32768
      error_message = "cloud-init user_data exceeds the Hetzner limit of 32 KiB."
    }
  }
}

###############################################################################
# Optional: private network, Floating IP
###############################################################################

resource "hcloud_server_network" "private" {
  count      = var.private_network_id == 0 ? 0 : 1
  server_id  = hcloud_server.uos.id
  network_id = var.private_network_id
}

data "hcloud_floating_ip" "devices" {
  count      = var.floating_ip == "" ? 0 : 1
  ip_address = var.floating_ip
}

# Assigning moves the Floating IP – and with it every device that informs to
# it – to this server. Only created when floating_ip_assign = true (cutover).
resource "hcloud_floating_ip_assignment" "devices" {
  count          = var.floating_ip != "" && var.floating_ip_assign ? 1 : 0
  floating_ip_id = data.hcloud_floating_ip.devices[0].id
  server_id      = hcloud_server.uos.id

  lifecycle {
    precondition {
      condition     = data.hcloud_floating_ip.devices[0].home_location == var.location
      error_message = "The Floating IP's home location differs from the server location; Hetzner only routes it within the same network zone. Check LOCATION."
    }
  }
}
