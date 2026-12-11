variable "hcloud_token" {
  description = "Hetzner Cloud API token (Read & Write) of the project."
  type        = string
  sensitive   = true

  validation {
    condition     = length(var.hcloud_token) == 64
    error_message = "The Hetzner API token must be 64 characters long."
  }
}

variable "server_name" {
  description = "Name and hostname of the server."
  type        = string
  default     = "unifi"

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.server_name))
    error_message = "server_name: only a-z, 0-9 and '-', max. 63 characters."
  }
}

variable "server_type" {
  description = "Hetzner server type. UniFi OS Server needs >= 15 GB free in /home; 4 vCPU / 8 GB recommended."
  type        = string
  default     = "cx33"
}

variable "location" {
  description = "Hetzner location (e.g. fsn1, nbg1, hel1)."
  type        = string
  default     = "fsn1"
}

variable "image" {
  description = "Operating system image (Ubuntu 24.04 or 26.04; UniFi OS Server needs podman >= 4.9.3)."
  type        = string
  default     = "ubuntu-26.04"

  validation {
    condition     = contains(["ubuntu-24.04", "ubuntu-26.04"], var.image)
    error_message = "Supported images: ubuntu-24.04, ubuntu-26.04 (older Ubuntu ships a podman that UniFi OS Server rejects)."
  }
}

variable "github_user" {
  description = "Optional: GitHub user whose public SSH keys (https://github.com/<user>.keys) are used. Empty = none."
  type        = string
  default     = ""

  validation {
    condition     = var.github_user == "" || can(regex("^[A-Za-z0-9-]{1,39}$", var.github_user))
    error_message = "Invalid GitHub username."
  }
}

variable "ssh_public_keys" {
  description = "Optional: additional public SSH keys (e.g. \"ssh-ed25519 AAAA...\")."
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for k in var.ssh_public_keys :
      can(regex("^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\\.com|sk-ecdsa-sha2-nistp256@openssh\\.com) [A-Za-z0-9+/]+={0,3}( .*)?$", trimspace(k)))
    ])
    error_message = "ssh_public_keys contains an invalid public SSH key."
  }
}

variable "admin_user" {
  description = "Login user on the server (root login is disabled)."
  type        = string
  default     = "uadmin"

  validation {
    condition     = can(regex("^[a-z_][a-z0-9_-]{0,31}$", var.admin_user)) && !contains(["root", "uosserver"], var.admin_user)
    error_message = "admin_user: valid Linux username, not root or uosserver."
  }
}

variable "admin_allowed_cidrs" {
  description = "Source networks for SSH. [\"any\"] = open everywhere (initial state). Later e.g. [\"203.0.113.10/32\"]."
  type        = list(string)
  default     = ["any"]

  validation {
    condition     = length(var.admin_allowed_cidrs) > 0 && alltrue([for c in var.admin_allowed_cidrs : c == "any" || can(cidrhost(c, 0))])
    error_message = "admin_allowed_cidrs: \"any\" or valid CIDR networks (e.g. 203.0.113.10/32)."
  }
}

variable "ui_allowed_cidrs" {
  description = "Source networks for the UniFi OS web UI (11443/tcp). Local accounts have no MFA, so restrict this once you know your networks."
  type        = list(string)
  default     = ["any"]

  validation {
    condition     = length(var.ui_allowed_cidrs) > 0 && alltrue([for c in var.ui_allowed_cidrs : c == "any" || can(cidrhost(c, 0))])
    error_message = "ui_allowed_cidrs: \"any\" or valid CIDR networks."
  }
}

variable "ssh_port" {
  description = "TCP port of the SSH server."
  type        = number
  default     = 2222

  validation {
    condition     = var.ssh_port >= 1 && var.ssh_port <= 65535 && floor(var.ssh_port) == var.ssh_port && !contains([80, 443, 3478, 5514, 5671, 6789, 8080, 8444, 8880, 8881, 8882, 9543, 10003, 11084, 11443, 27117, 28082], var.ssh_port)
    error_message = "ssh_port: 1–65535 and not used by UniFi OS Server (80, 443, 3478, 5514, 5671, 6789, 8080, 8444, 8880–8882, 9543, 10003, 11084, 11443, 27117, 28082)."
  }
}

variable "uos_domain" {
  description = "FQDN of the UniFi OS Server, e.g. unifi.example.com. Devices inform to this name; the certificate is issued for it."
  type        = string

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,}$", var.uos_domain))
    error_message = "uos_domain must be a valid lowercase FQDN."
  }
}

variable "letsencrypt_email" {
  description = "Email address for Let's Encrypt."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.letsencrypt_email))
    error_message = "letsencrypt_email is not a valid email address."
  }
}

variable "uos_version" {
  description = "UniFi OS Server version to install (e.g. 6.0.24) or \"latest\". Resolved and verified via fw-update.ui.com."
  type        = string
  default     = "6.0.24"

  validation {
    condition     = var.uos_version == "latest" || can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.uos_version))
    error_message = "uos_version: \"latest\" or MAJOR.MINOR.PATCH."
  }
}

variable "enable_remote_syslog" {
  description = "Open 5514/udp for device syslog, filtered by a dynamic allowlist of IPs that UniFi accepted /inform from."
  type        = bool
  default     = true
}

variable "syslog_retention_days" {
  description = "Delete device syslog files older than this many days."
  type        = number
  default     = 30

  validation {
    condition     = var.syslog_retention_days >= 1 && floor(var.syslog_retention_days) == var.syslog_retention_days
    error_message = "syslog_retention_days must be a whole number >= 1."
  }
}

variable "enable_guest_portal" {
  description = "Open the guest portal ports (8444/tcp, 8880–8882/tcp)."
  type        = bool
  default     = false
}

variable "enable_speedtest" {
  description = "Open 6789/tcp for the UniFi mobile speed test."
  type        = bool
  default     = false
}

variable "floating_ip" {
  description = "Optional: existing Hetzner Floating IP (IPv4) the devices use. Configured on the server; assigned only if floating_ip_assign = true."
  type        = string
  default     = ""

  validation {
    condition     = var.floating_ip == "" || can(regex("^((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\\.){3}(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])$", var.floating_ip))
    error_message = "floating_ip must be empty or an IPv4 address."
  }
}

variable "floating_ip_assign" {
  description = "Assign floating_ip to this server. Moves all devices to this server! Set by './setup.sh cutover'."
  type        = bool
  default     = false
}

variable "private_network_id" {
  description = "Optional: ID of an existing Hetzner private network to attach (0 = none)."
  type        = number
  default     = 0
}

variable "swap_size_mb" {
  description = "Size of the swap file in MB (UniFi OS Server warns without swap). 0 = no swap file."
  type        = number
  default     = 2048
}

variable "timezone" {
  description = "Time zone of the server."
  type        = string
  default     = "Europe/Zurich"
}

variable "auto_reboot_time" {
  description = "Time for automatic reboots after security updates (HH:MM) or \"off\"."
  type        = string
  default     = "04:00"

  validation {
    condition     = var.auto_reboot_time == "off" || can(regex("^([01][0-9]|2[0-3]):[0-5][0-9]$", var.auto_reboot_time))
    error_message = "auto_reboot_time: HH:MM or \"off\"."
  }
}

variable "protection" {
  description = "Enable Hetzner delete/rebuild protection (also prevents 'destroy')."
  type        = bool
  default     = false
}
