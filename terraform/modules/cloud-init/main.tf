# Renders the cloud-init user_data. No providers: the same module is used by
# terraform/main.tf (real deployment) and tests/render (local dress rehearsal).

locals {
  server_dir = "${path.module}/../../../server"
  tpl_dir    = "${path.module}/templates"

  files = concat(
    [
      { path = "/etc/ssh/sshd_config.d/00-uos-hardening.conf", mode = "0644", content = templatefile("${local.tpl_dir}/sshd-hardening.conf.tftpl", {
        admin_user = var.admin_user
        ssh_port   = var.ssh_port
      }) },
      { path = "/etc/fail2ban/jail.local", mode = "0644", content = templatefile("${local.tpl_dir}/fail2ban-jail.local.tftpl", {
        ssh_port = var.ssh_port
      }) },
      { path = "/etc/apt/apt.conf.d/21auto-upgrades-uos", mode = "0644", content = file("${local.server_dir}/21auto-upgrades-uos") },
      { path = "/etc/apt/apt.conf.d/52unattended-upgrades-uos", mode = "0644", content = templatefile("${local.tpl_dir}/52unattended-upgrades-local.tftpl", {
        auto_reboot      = var.auto_reboot_time != "off"
        auto_reboot_time = var.auto_reboot_time == "off" ? "04:00" : var.auto_reboot_time
      }) },
      { path = "/etc/uos-setup/settings.env", mode = "0600", content = templatefile("${local.tpl_dir}/settings.env.tftpl", {
        admin_user            = var.admin_user
        admin_cidrs           = join(" ", var.admin_cidrs)
        ui_cidrs              = join(" ", var.ui_cidrs)
        ssh_port              = var.ssh_port
        uos_domain            = var.uos_domain
        letsencrypt_email     = var.letsencrypt_email
        uos_version           = var.uos_version
        enable_remote_syslog  = var.enable_remote_syslog
        syslog_retention_days = var.syslog_retention_days
        enable_guest_portal   = var.enable_guest_portal
        enable_speedtest      = var.enable_speedtest
        floating_ip           = var.floating_ip
        swap_size_mb          = var.swap_size_mb
      }) },
      { path = "/etc/uos-setup/uos-syslog.nft", mode = "0644", content = file("${local.server_dir}/uos-syslog.nft") },
      { path = "/etc/systemd/system/uos-syslog-firewall.service", mode = "0644", content = file("${local.server_dir}/systemd/uos-syslog-firewall.service") },
      { path = "/etc/systemd/system/uos-syslog-allowlist.service", mode = "0644", content = file("${local.server_dir}/systemd/uos-syslog-allowlist.service") },
      { path = "/etc/systemd/system/uos-syslog-allowlist.timer", mode = "0644", content = file("${local.server_dir}/systemd/uos-syslog-allowlist.timer") },
      { path = "/etc/systemd/system/uos-syslog-cleanup.service", mode = "0644", content = file("${local.server_dir}/systemd/uos-syslog-cleanup.service") },
      { path = "/etc/systemd/system/uos-syslog-cleanup.timer", mode = "0644", content = file("${local.server_dir}/systemd/uos-syslog-cleanup.timer") },
    ],
    [for name in ["bootstrap", "firewall", "admin-access", "install", "cert", "syslog-allowlist", "syslog-cleanup"] :
      { path = "/usr/local/sbin/uos-${name}", mode = "0755", content = file("${local.server_dir}/uos-${name}.sh") }
    ],
    var.floating_ip == "" ? [] : [
      { path = "/etc/netplan/60-floating-ip.yaml", mode = "0600", content = templatefile("${local.tpl_dir}/60-floating-ip.yaml.tftpl", {
        floating_ip = var.floating_ip
      }) },
    ],
  )

  user_data = templatefile("${local.tpl_dir}/cloud-init.yaml.tftpl", {
    hostname      = var.hostname
    timezone      = var.timezone
    admin_user    = var.admin_user
    ssh_keys_json = jsonencode(var.ssh_keys)
    files = [for f in local.files : {
      path    = f.path
      mode    = f.mode
      content = base64gzip(f.content)
    }]
  })
}
