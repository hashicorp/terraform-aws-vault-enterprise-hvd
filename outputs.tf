# Copyright IBM Corp. 2024, 2026
# SPDX-License-Identifier: MPL-2.0

output "vault_load_balancer_name" {
  value       = var.load_balancing_scheme == "NONE" ? null : aws_lb.vault_lb[0].dns_name
  description = "The DNS name of the load balancer."
}

output "vault_load_balancer_security_group_id" {
  value       = var.load_balancing_scheme == "NONE" ? null : aws_security_group.lb[0].id
  description = "The ID of the load balancer security group. Allow ingress to this group on 8200 (or specified `var.vault_port_api`) to access Vault through the LB."
}

output "vault_cli_config" {
  description = "Environment variables to configure the Vault CLI"
  value       = <<-EOF
    %{if var.load_balancing_scheme != "NONE"~}
    export VAULT_ADDR=https://${aws_lb.vault_lb[0].dns_name}:8200
    %{else~}
    # No load balancer created; set VAULT_ADDR to the IPV4 address of any Vault instance
    export VAULT_ADDR=https://<instance-ipv4>:8200
    %{endif~}
    export VAULT_TLS_SERVER_NAME=${var.vault_fqdn}
    %{if var.sm_vault_tls_ca_bundle != null~}
    export VAULT_CACERT=<path/to/ca-certificate>
    %{endif~}
  EOF
}


output "vault_cluster_target_group_arn" {
  description = "ARN of the Vault cluster port (8201) target group"
  value       = var.load_balancing_scheme == "NONE" || !var.enable_vault_cluster_port_listener ? null : aws_lb_target_group.vault_cluster[0].arn
}

output "vault_cluster_listener_arn" {
  description = "ARN of the Vault cluster port (8201) listener"
  value       = var.load_balancing_scheme == "NONE" || !var.enable_vault_cluster_port_listener ? null : aws_lb_listener.vault_cluster[0].arn
}

output "crypto_inventory" {
  description = "Cryptographic settings and key/certificate references used by this deployment (no secret values)."
  value = {
    cloud         = "aws"
    vault_version = var.vault_version
    listener = {
      api_port                           = var.vault_port_api
      cluster_port                       = var.vault_port_cluster
      tls_min_version                    = var.vault_tls_min_version
      tls_cipher_suites                  = var.vault_tls_cipher_suites
      tls_disable_client_certs           = var.vault_tls_disable_client_certs
      tls_require_and_verify_client_cert = var.vault_tls_require_and_verify_client_cert
    }
    load_balancer = var.load_balancing_scheme == "NONE" ? {
      type            = null
      scheme          = "none"
      tls_termination = null
      } : {
      type            = "network"
      scheme          = lower(var.load_balancing_scheme)
      tls_termination = "passthrough"
    }
    tls_material = {
      cert                   = var.sm_vault_tls_cert_arn
      key                    = var.sm_vault_tls_cert_key_arn
      ca_bundle              = var.sm_vault_tls_ca_bundle
      startup_check_enforced = var.vault_tls_enforce_strong_keys
    }
    seal = {
      type = var.vault_seal_type
      key  = var.vault_seal_type == "awskms" ? var.vault_seal_awskms_key_arn : null
    }
    disk_encryption = {
      key = var.vm_ebs_kms_key_id
    }
  }
}
