# Copyright IBM Corp. 2024, 2026
# SPDX-License-Identifier: MPL-2.0

mock_provider "aws" {
  mock_data "aws_region" {
    defaults = {
      name = "us-east-1"
    }
  }

  mock_data "aws_kms_key" {
    defaults = {
      arn = "arn:aws:kms:us-east-2:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab"
    }
  }

  mock_data "aws_vpc" {
    defaults = {
      cidr_block = "10.0.0.0/16"
    }
  }
}

variables {
  vault_fqdn                = "vault.example.com"
  sm_vault_license_arn      = "arn:aws:secretsmanager:us-east-1:111111111111:secret:vault-license"
  sm_vault_tls_ca_bundle    = "arn:aws:secretsmanager:us-east-1:111111111111:secret:vault-ca"
  sm_vault_tls_cert_arn     = "arn:aws:secretsmanager:us-east-1:111111111111:secret:vault-cert"
  sm_vault_tls_cert_key_arn = "arn:aws:secretsmanager:us-east-1:111111111111:secret:vault-key"
  # Under mock_provider, aws provider v6.75.0 rejects KMS key IDs and ARNs in key_id; aliases pass.
  vault_seal_awskms_key_arn = "alias/vault-unseal"
  net_vpc_id                = "vpc-00000000000000000"
  net_vault_subnet_ids      = ["subnet-00000000000000001"]
  net_lb_subnet_ids         = ["subnet-00000000000000002"]
}

run "tls_listener_settings_not_rendered_by_default" {
  command = plan

  assert {
    condition     = !strcontains(local.user_data_template_rendered, "tls_min_version") && !strcontains(local.user_data_template_rendered, "tls_cipher_suites")
    error_message = "tls_min_version and tls_cipher_suites must not be written to server.hcl when the variables are null."
  }

  assert {
    condition     = strcontains(local.user_data_template_rendered, "Set vault_tls_enforce_strong_keys = true to stop startup on these findings.") && !strcontains(local.user_data_template_rendered, "exit_script 8")
    error_message = "Certificate findings must only be logged as warnings when vault_tls_enforce_strong_keys is false."
  }

  assert {
    condition     = strcontains(local.user_data_template_rendered, "check_cert_algorithms \"$VAULT_DIR_TLS/ca.pem\" \"CA bundle\"") && strcontains(local.user_data_template_rendered, "export VAULT_CACERT=")
    error_message = "The CA bundle must be checked and exported to the Vault CLI when sm_vault_tls_ca_bundle is set."
  }
}

run "tls_listener_settings_rendered_when_set" {
  command = plan

  variables {
    vault_tls_min_version         = "tls13"
    vault_tls_cipher_suites       = ["TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384", "TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384"]
    vault_tls_enforce_strong_keys = true
  }

  assert {
    condition     = can(regex("tls_min_version\\s+= \"tls13\"", local.user_data_template_rendered))
    error_message = "tls_min_version must be rendered in the listener when vault_tls_min_version is set."
  }

  assert {
    condition     = can(regex("tls_cipher_suites\\s+= \"TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384,TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384\"", local.user_data_template_rendered))
    error_message = "tls_cipher_suites must be rendered as a comma-separated string when vault_tls_cipher_suites is set."
  }

  assert {
    condition     = strcontains(local.user_data_template_rendered, "exit_script 8")
    error_message = "Certificate findings must stop the startup script when vault_tls_enforce_strong_keys is true."
  }
}

run "ca_bundle_checks_skipped_without_ca_bundle" {
  command = plan

  variables {
    sm_vault_tls_ca_bundle = null
  }

  assert {
    condition     = !strcontains(local.user_data_template_rendered, "\"CA bundle\"") && !strcontains(local.user_data_template_rendered, "VAULT_CACERT")
    error_message = "The CA bundle check and VAULT_CACERT must be omitted when sm_vault_tls_ca_bundle is null."
  }
}

run "invalid_tls_min_version_rejected" {
  command = plan

  variables {
    vault_tls_min_version = "tls11"
  }

  expect_failures = [
    var.vault_tls_min_version,
  ]
}
