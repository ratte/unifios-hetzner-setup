output "server_id" {
  value = hcloud_server.uos.id
}

output "ipv4" {
  value = hcloud_server.uos.ipv4_address
}

output "ipv6" {
  value = hcloud_server.uos.ipv6_address
}

output "admin_user" {
  value = var.admin_user
}

output "uos_domain" {
  value = var.uos_domain
}

output "ui_url" {
  value = "https://${var.uos_domain}:11443"
}

output "inform_url" {
  value = "http://${var.uos_domain}:8080/inform"
}

output "floating_ip" {
  value = var.floating_ip
}

output "floating_ip_assigned" {
  value = length(hcloud_floating_ip_assignment.devices) > 0
}

# IP the domain must resolve to: the Floating IP if one is used, else the server IP.
output "public_ip" {
  value = var.floating_ip != "" ? var.floating_ip : hcloud_server.uos.ipv4_address
}

output "ssh_port" {
  value = var.ssh_port
}

output "ssh_command" {
  value = "ssh -p ${var.ssh_port} ${var.admin_user}@${hcloud_server.uos.ipv4_address}"
}

output "ssh_key_ids" {
  value = local.server_ssh_key_ids
}
