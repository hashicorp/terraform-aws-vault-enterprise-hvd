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

run "startup_script_shell_safety" {
  command = plan

  assert {
    condition     = strcontains(local.user_data_template_rendered, "set -Eeuo pipefail") && strcontains(local.user_data_template_rendered, "trap 'log \"ERROR\" \"Command failed at line $LINENO (exit $?)\"' ERR")
    error_message = "The startup script must use set -Eeuo pipefail and the line-number ERR trap."
  }

  assert {
    condition     = !can(regex("set -[a-zA-Z]*x", local.user_data_template_rendered))
    error_message = "The startup script must not enable shell tracing."
  }
}

run "secret_reference_accepts_null_ca_bundle" {
  command = plan

  variables {
    sm_vault_tls_ca_bundle = null
  }
}

run "secret_reference_rejects_secret_value" {
  command = plan

  variables {
    sm_vault_tls_cert_key_arn = "-----BEGIN PRIVATE KEY-----"
  }

  expect_failures = [var.sm_vault_tls_cert_key_arn]
}
