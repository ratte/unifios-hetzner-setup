# Inputs are validated in the root module (terraform/variables.tf).
variable "hostname" { type = string }
variable "timezone" { type = string }
variable "admin_user" { type = string }
variable "ssh_keys" { type = list(string) }
variable "ssh_port" { type = number }
variable "admin_cidrs" { type = list(string) }
variable "ui_cidrs" { type = list(string) }
variable "uos_domain" { type = string }
variable "letsencrypt_email" { type = string }
variable "uos_version" { type = string }
variable "enable_remote_syslog" { type = bool }
variable "syslog_retention_days" { type = number }
variable "enable_guest_portal" { type = bool }
variable "enable_speedtest" { type = bool }
variable "floating_ip" { type = string }
variable "swap_size_mb" { type = number }
variable "auto_reboot_time" { type = string }
