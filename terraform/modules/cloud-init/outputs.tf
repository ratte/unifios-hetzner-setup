output "user_data" {
  description = "Rendered cloud-config (gzip+base64 encoded files, no secrets)."
  value       = local.user_data
}
