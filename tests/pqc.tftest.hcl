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

# vault_seal_awskms_key_arn is set per run so the shamir runs can leave it at its default.
variables {
  vault_fqdn                = "vault.example.com"
  sm_vault_license_arn      = "arn:aws:secretsmanager:us-east-1:111111111111:secret:vault-license"
  sm_vault_tls_ca_bundle    = "arn:aws:secretsmanager:us-east-1:111111111111:secret:vault-ca"
  sm_vault_tls_cert_arn     = "arn:aws:secretsmanager:us-east-1:111111111111:secret:vault-cert"
  sm_vault_tls_cert_key_arn = "arn:aws:secretsmanager:us-east-1:111111111111:secret:vault-key"
  net_vpc_id                = "vpc-00000000000000000"
  net_vault_subnet_ids      = ["subnet-00000000000000001"]
  net_lb_subnet_ids         = ["subnet-00000000000000002"]
}

run "tls_listener_settings_not_rendered_by_default" {
  command = plan

  variables {
    # Under mock_provider, aws provider v6.75.0 rejects KMS key IDs and ARNs in key_id; aliases pass.
    vault_seal_awskms_key_arn = "alias/vault-unseal"
  }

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
    # Under mock_provider, aws provider v6.75.0 rejects KMS key IDs and ARNs in key_id; aliases pass.
    vault_seal_awskms_key_arn     = "alias/vault-unseal"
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
    # Under mock_provider, aws provider v6.75.0 rejects KMS key IDs and ARNs in key_id; aliases pass.
    vault_seal_awskms_key_arn = "alias/vault-unseal"
    sm_vault_tls_ca_bundle    = null
  }

  assert {
    condition     = !strcontains(local.user_data_template_rendered, "\"CA bundle\"") && !strcontains(local.user_data_template_rendered, "VAULT_CACERT")
    error_message = "The CA bundle check and VAULT_CACERT must be omitted when sm_vault_tls_ca_bundle is null."
  }
}

run "invalid_tls_min_version_rejected" {
  command = plan

  variables {
    # Under mock_provider, aws provider v6.75.0 rejects KMS key IDs and ARNs in key_id; aliases pass.
    vault_seal_awskms_key_arn = "alias/vault-unseal"
    vault_tls_min_version     = "tls11"
  }

  expect_failures = [
    var.vault_tls_min_version,
  ]
}

run "shamir_seal_without_kms_key" {
  command = plan

  variables {
    vault_seal_type           = "shamir"
    vault_seal_awskms_key_arn = null
  }

  assert {
    condition     = length(data.aws_kms_key.vault_unseal) == 0
    error_message = "The KMS key data source must not be read when vault_seal_type is shamir."
  }

  assert {
    condition     = can(jsondecode(aws_iam_role_policy.main.policy)) && !strcontains(aws_iam_role_policy.main.policy, "kms:Decrypt") && !strcontains(local.user_data_template_rendered, "seal \"awskms\"")
    error_message = "Neither the IAM policy nor server.hcl may reference AWS KMS when vault_seal_type is shamir."
  }

  assert {
    condition     = output.crypto_inventory.seal.type == "shamir" && output.crypto_inventory.seal.key == null
    error_message = "crypto_inventory must report the shamir seal with no KMS key."
  }
}

run "crypto_inventory_references_only" {
  command = plan

  variables {
    # Under mock_provider, aws provider v6.75.0 rejects KMS key IDs and ARNs in key_id; aliases pass.
    vault_seal_awskms_key_arn     = "alias/vault-unseal"
    vault_tls_min_version         = "tls13"
    vault_tls_enforce_strong_keys = true
  }

  assert {
    condition     = output.crypto_inventory.listener.tls_min_version == "tls13" && output.crypto_inventory.tls_material.startup_check_enforced == true
    error_message = "crypto_inventory must report the listener and startup check settings."
  }

  assert {
    condition     = output.crypto_inventory.load_balancer == { type = "network", scheme = "internal", tls_termination = "passthrough" }
    error_message = "crypto_inventory must report the network load balancer with TLS passthrough."
  }

  assert {
    condition     = output.crypto_inventory.cloud == "aws" && output.crypto_inventory.tls_material.cert == var.sm_vault_tls_cert_arn && output.crypto_inventory.tls_material.key == var.sm_vault_tls_cert_key_arn && output.crypto_inventory.tls_material.ca_bundle == var.sm_vault_tls_ca_bundle && output.crypto_inventory.seal == { type = "awskms", key = "alias/vault-unseal" } && output.crypto_inventory.disk_encryption.key == null
    error_message = "crypto_inventory must hold secret references, the seal type and the EBS key reference."
  }
}

run "shamir_without_seal_key_inputs" {
  command = plan

  variables {
    vault_seal_type = "shamir"
  }

  assert {
    condition     = var.vault_seal_awskms_key_arn == null && length(data.aws_kms_key.vault_unseal) == 0
    error_message = "vault_seal_awskms_key_arn must default to null and the KMS key must not be read with the shamir seal."
  }

  assert {
    condition     = output.crypto_inventory.seal.type == "shamir" && output.crypto_inventory.seal.key == null
    error_message = "crypto_inventory must report the shamir seal with no key."
  }
}

run "crypto_inventory_without_load_balancer" {
  command = plan

  variables {
    # Under mock_provider, aws provider v6.75.0 rejects KMS key IDs and ARNs in key_id; aliases pass.
    vault_seal_awskms_key_arn = "alias/vault-unseal"
    load_balancing_scheme     = "NONE"
  }

  assert {
    condition     = output.crypto_inventory.load_balancer.type == null && output.crypto_inventory.load_balancer.scheme == "none" && output.crypto_inventory.load_balancer.tls_termination == null
    error_message = "crypto_inventory must report no load balancer when load_balancing_scheme is NONE."
  }
}

run "awskms_without_key_fails" {
  command = plan

  variables {
    vault_seal_type = "awskms"
  }

  expect_failures = [var.vault_seal_awskms_key_arn]
}
