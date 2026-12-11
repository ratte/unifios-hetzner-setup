# Offline render test of the cloud-init module (used by scripts/check-cloud-init.sh).
# No providers, no Hetzner access. Example values only.

locals {
  common = {
    hostname              = "unifi"
    timezone              = "Europe/Zurich"
    admin_user            = "uadmin"
    ssh_keys              = ["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleExampleExampleExampleExampleExample"]
    ssh_port              = 2222
    admin_cidrs           = ["any"]
    ui_cidrs              = ["198.51.100.7/32"]
    uos_domain            = "unifi.example.com"
    letsencrypt_email     = "admin@example.com"
    uos_version           = "6.0.24"
    enable_remote_syslog  = true
    syslog_retention_days = 30
    enable_guest_portal   = false
    enable_speedtest      = false
    swap_size_mb          = 2048
    auto_reboot_time      = "04:00"
  }
}

module "with_floating_ip" {
  source = "../../terraform/modules/cloud-init"

  hostname              = local.common.hostname
  timezone              = local.common.timezone
  admin_user            = local.common.admin_user
  ssh_keys              = local.common.ssh_keys
  ssh_port              = local.common.ssh_port
  admin_cidrs           = local.common.admin_cidrs
  ui_cidrs              = local.common.ui_cidrs
  uos_domain            = local.common.uos_domain
  letsencrypt_email     = local.common.letsencrypt_email
  uos_version           = local.common.uos_version
  enable_remote_syslog  = local.common.enable_remote_syslog
  syslog_retention_days = local.common.syslog_retention_days
  enable_guest_portal   = local.common.enable_guest_portal
  enable_speedtest      = local.common.enable_speedtest
  floating_ip           = "192.0.2.10"
  swap_size_mb          = local.common.swap_size_mb
  auto_reboot_time      = local.common.auto_reboot_time
}

module "without_floating_ip" {
  source = "../../terraform/modules/cloud-init"

  hostname              = local.common.hostname
  timezone              = local.common.timezone
  admin_user            = local.common.admin_user
  ssh_keys              = local.common.ssh_keys
  ssh_port              = local.common.ssh_port
  admin_cidrs           = local.common.admin_cidrs
  ui_cidrs              = local.common.ui_cidrs
  uos_domain            = local.common.uos_domain
  letsencrypt_email     = local.common.letsencrypt_email
  uos_version           = local.common.uos_version
  enable_remote_syslog  = local.common.enable_remote_syslog
  syslog_retention_days = local.common.syslog_retention_days
  enable_guest_portal   = local.common.enable_guest_portal
  enable_speedtest      = local.common.enable_speedtest
  floating_ip           = ""
  swap_size_mb          = local.common.swap_size_mb
  auto_reboot_time      = "off"
}
