# Renders the user_data for the Vagrant test VM (used by run.sh).
variable "ssh_key" { type = string }

module "cloud_init" {
  source = "../../terraform/modules/cloud-init"

  hostname              = "unifi"
  timezone              = "Europe/Zurich"
  admin_user            = "uadmin"
  ssh_keys              = [var.ssh_key]
  ssh_port              = 2222
  admin_cidrs           = ["any"]
  uos_domain            = "unifi.example.com"
  letsencrypt_email     = "admin@example.com"
  uos_version           = "6.0.24"
  enable_remote_syslog  = true
  syslog_retention_days = 30
  enable_guest_portal   = false
  enable_speedtest      = false
  floating_ip           = "192.0.2.10"
  swap_size_mb          = 2048
  auto_reboot_time      = "off"
}

output "user_data" {
  value = module.cloud_init.user_data
}
