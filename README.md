# Vault Enterprise HVD on AWS EC2

Terraform module aligned with HashiCorp Validated Designs (HVD) to deploy Vault Enterprise on Amazon Web Services (AWS) using EC2 instances. This module deploys Vault Enterprise with integrated storage.

![HVD Vault Architecture diagram](https://raw.githubusercontent.com/hashicorp/terraform-aws-vault-enterprise-hvd/main/docs/images/080-hvd-vault-networking-diagram.png "HVD Vault Architecture diagram")

## Prerequisites

This module requires the following to already be in place in AWS:

* A [VPC](https://docs.aws.amazon.com/vpc/latest/userguide/VPC_Subnets.html#vpc-subnet-basics) with the following:
  * [3 private subnet(s)](https://docs.aws.amazon.com/vpc/latest/userguide/VPC_Subnets.html#subnet-basics) in distinct Availability Zones
  * [NAT Gateway(s)](https://docs.aws.amazon.com/vpc/latest/userguide/vpc-nat-gateway.html) to support product installation and OS patching
* A dedicated [KMS Key](https://docs.aws.amazon.com/kms/latest/developerguide/create-keys.html) to support auto-unseal
* TLS certificate with intermediate certs, certificate private key and CA certificate (required for privately signed cert)
* Access to [Secrets Manager](https://aws.amazon.com/secrets-manager/) for initial secrets such as product license and TLS certificate material
* (Optional) A [Route53 Hosted Zone](https://docs.aws.amazon.com/Route53/latest/DeveloperGuide/hosted-zones-working-with.html) if using `create_route53_vault_dns_record`
* AWS API credentials for Terraform to deploy:
  * AWS Autoscaling Group, Launch Template and Placement Group
  * AWS IAM Roles and Instance Profile
  * AWS Load Balancer, Listener and Target Group
  * AWS Security Group and Security Group Rules

## Supported operating systems

This module supports the following Linux distributions via the `ec2_os_distro` variable:

| Distribution | Value | AMI source |
|--------------|-------|------------|
| Ubuntu 22.04 LTS | `ubuntu` (default) | Canonical |
| RHEL 9 | `rhel` | Red Hat |
| Amazon Linux 2023 | `al2023` | Amazon |
| CentOS | `centos` | Custom AMI required |

> **Note:** For CentOS deployments, you must provide a custom AMI ID via `vm_image_id`.

## Architecture support

This module supports both x86_64 (amd64) and ARM64 (aarch64) instances. The install script automatically detects the system architecture and downloads the appropriate Vault binary.

## Cryptography and post-quantum readiness

### Settings

| Variable | Default | Effect |
| --- | --- | --- |
| `vault_tls_min_version` | `null` (Vault's built-in default) | Minimum TLS version on the Vault API listener: `tls12` or `tls13` |
| `vault_tls_cipher_suites` | `null` (Vault's built-in defaults) | TLS 1.2 cipher suites on the Vault API listener. No effect on TLS 1.3 |
| `vault_tls_enforce_strong_keys` | `false` | Stop the startup script before Vault starts when the boot-time certificate check finds an issue, instead of logging a warning |

With these variables unset, the rendered Vault configuration is unchanged.

**Upgrading:** Existing instances keep running the startup script they booted with. The Auto Scaling group applies the new launch template only to instances it launches, so replace instances (for example with an instance refresh) to apply these settings and the certificate check. If you are upgrading from 0.3.0–0.5.0, those releases could write the Vault TLS private key to the boot logs and the EC2 console output; if that concerns you, consider replacing the Vault TLS certificate and key.

### Recommended profiles

- **CNSA 1.0 interim:** `vault_tls_min_version = "tls12"` and `vault_tls_cipher_suites = ["TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384", "TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384"]`.
- **Post-quantum hybrid key exchange:** `vault_tls_min_version = "tls13"` and a `vault_version` from the table below. Hybrid key exchange is only available in TLS 1.3.

### Vault versions

First Vault Enterprise release in each line whose TLS stack offers each hybrid group, measured on 2026-12-08 with official `linux_arm64` builds. "Inferred" means the release was not tested and the result is inferred from the Go version it was built with.

| Release line | First with `X25519MLKEM768` | First with `SecP384r1MLKEM1024` |
| --- | --- | --- |
| 1.19.x | 1.19.4 | 1.19.22 |
| 1.20.x | 1.20.0 (inferred) | 1.20.16 |
| 1.21.x | 1.21.0 (inferred) | 1.21.11 |
| 2.x | 2.0.0 | 2.0.0 |

FIPS 140-3 builds offer neither group (measured on 2.2.2 FIPS 140-3).

### Certificates

- Use a P-384 or RSA-3072 (or larger) key for both the leaf certificate and the CA, with SHA-384 signatures.
- At boot, the startup script checks the TLS certificate, its chain and the CA bundle. It logs each certificate's key algorithm, key size or curve and signature algorithm, and checks that the private key matches the certificate. It reports RSA keys under 3072 bits, EC curves other than P-384 or P-521, Ed25519 or Ed448 keys, and SHA-1 or MD5 signatures. Only public certificate data is logged.
- By default, findings are logged as warnings and Vault still starts. Set `vault_tls_enforce_strong_keys = true` to stop the startup script with exit code 8 before Vault starts.
- Whenever a CA bundle is supplied (`sm_vault_tls_ca_bundle`), it is also set as `leader_ca_cert_file` for Raft auto-join and exported as `VAULT_CACERT` for the Vault CLI on each node.

### What Terraform doesn't control

- The TLS stack is part of the Vault binary. Which hybrid groups are offered depends on `vault_version`, not on this module.
- The load balancer is a Network Load Balancer with TCP passthrough. TLS terminates on the Vault nodes, so the listener settings above apply end to end.
- Clients must offer a hybrid group too. In testing, RHEL 9's default OpenSSL sent only an X25519 key share and connected with classic key exchange.

### Secret handling

- The module passes Secrets Manager ARNs to the instances, never secret values. Instance user data holds references only.
- Secret inputs must be Secrets Manager secret ARNs. `terraform plan` rejects anything else; earlier releases used a non-ARN value as the secret itself, and that fallback is removed.
- The startup script streams each secret straight to a file readable only by the Vault user. Secrets are never held in shell variables.
- TLS secrets may be stored base64-encoded or as plain PEM.

### Debugging the startup script

- The startup script logs its progress to `/var/log/vault-cloud-init.log`.
- Shell tracing (`set -x`) is off, so commands are no longer echoed to `/var/log/cloud-init-output.log` and the EC2 console output, and the startup output is less verbose than in earlier releases. Tracing would print values rendered into the script.
- When a command fails, an error trap logs the line number and exit code. Find the failing command at that line of the rendered startup script.

## Deployment

Upon first deployment, Vault servers will auto-join and form a fresh cluster. The cluster will be in an uninitialized, sealed state. An operator must then connect to the cluster to initialize Vault. If auto-unseal is used via AWS KMS, the Vault nodes will automatically unseal upon initialization. If the Shamir seal is used, the operator must manually unseal each node

### Next steps

* <https://developer.hashicorp.com/vault/tutorials/day-one-raft/raft-deployment-guide#check-the-status-of-vault>
* <https://developer.hashicorp.com/vault/tutorials/day-one-raft/raft-deployment-guide#initialize-vault>
* <https://developer.hashicorp.com/vault/tutorials/day-one-raft/raft-deployment-guide#unseal-vault>

### Deployment options

see [Deployment customizations](https://github.com/hashicorp/terraform-aws-vault-enterprise-hvd/blob/0.4.0/docs/vault-deployment-customizations.md)

### Examples

Example deployment scenarios can be found in the [`examples`](https://github.com/hashicorp/terraform-aws-vault-enterprise-hvd/blob/0.4.0/examples) directory of this repo. These examples cover multiple capabilities of the module and are meant to serve as a starting point for operators.

### Troubleshooting

see [Deployment Troubleshooting](https://github.com/hashicorp/terraform-aws-vault-enterprise-hvd/blob/0.4.0/docs/vault-deployment-troubleshooting.md)

## Module support

This open source software is maintained by the HashiCorp Technical Field Organization, independently of our enterprise products. While our Support Engineering team provides dedicated support for our enterprise offerings, this open source software is not included.

* For help using this open source software, please engage your account team.
* To report bugs/issues with this open source software, please open them directly against this code repository using the GitHub issues feature.

Please note that there is no official Service Level Agreement (SLA) for support of this software as a HashiCorp customer. This software falls under the definition of Community Software/Versions in your Agreement. We appreciate your understanding and collaboration in improving our open source projects.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.9 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 5.0 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_aws"></a> [aws](#provider\_aws) | >= 5.0 |

## Resources

| Name | Type |
|------|------|
| [aws_autoscaling_group.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/autoscaling_group) | resource |
| [aws_iam_instance_profile.vault_iam_instance_profile](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_instance_profile) | resource |
| [aws_iam_role.vault_iam_role](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy_attachment.aws_ssm](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_launch_template.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/launch_template) | resource |
| [aws_lb.vault_lb](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lb) | resource |
| [aws_lb_listener.vault_api](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lb_listener) | resource |
| [aws_lb_listener.vault_cluster](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lb_listener) | resource |
| [aws_lb_target_group.vault_api](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lb_target_group) | resource |
| [aws_lb_target_group.vault_cluster](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lb_target_group) | resource |
| [aws_placement_group.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/placement_group) | resource |
| [aws_route53_record.alias_record](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route53_record) | resource |
| [aws_security_group.lb](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_security_group.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_security_group_rule.egress_all](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group_rule) | resource |
| [aws_security_group_rule.egress_lb](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group_rule) | resource |
| [aws_security_group_rule.egress_lb_cluster](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group_rule) | resource |
| [aws_security_group_rule.ingress_ssh_cidr](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group_rule) | resource |
| [aws_security_group_rule.ingress_ssh_sg_ids](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group_rule) | resource |
| [aws_security_group_rule.ingress_vault_api](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group_rule) | resource |
| [aws_security_group_rule.ingress_vault_api_cidr](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group_rule) | resource |
| [aws_security_group_rule.ingress_vault_api_lb](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group_rule) | resource |
| [aws_security_group_rule.ingress_vault_api_lb_cidr](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group_rule) | resource |
| [aws_security_group_rule.ingress_vault_api_lb_sg_ids](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group_rule) | resource |
| [aws_security_group_rule.ingress_vault_api_sg_ids](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group_rule) | resource |
| [aws_security_group_rule.ingress_vault_cluster](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group_rule) | resource |
| [aws_security_group_rule.ingress_vault_cluster_lb](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group_rule) | resource |
| [aws_security_group_rule.ingress_vault_cluster_lb_cidr](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group_rule) | resource |
| [aws_ami.al2023](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ami) | data source |
| [aws_ami.rhel](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ami) | data source |
| [aws_ami.selected](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ami) | data source |
| [aws_ami.ubuntu](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ami) | data source |
| [aws_kms_key.vault_unseal](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/kms_key) | data source |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |
| [aws_route53_zone.vault](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/route53_zone) | data source |
| [aws_vpc.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/vpc) | data source |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_net_lb_subnet_ids"></a> [net\_lb\_subnet\_ids](#input\_net\_lb\_subnet\_ids) | The subnet IDs in the VPC to host the load balancer in. | `list(string)` | n/a | yes |
| <a name="input_net_vault_subnet_ids"></a> [net\_vault\_subnet\_ids](#input\_net\_vault\_subnet\_ids) | (required) The subnet IDs in the VPC to host the Vault servers in | `list(string)` | n/a | yes |
| <a name="input_net_vpc_id"></a> [net\_vpc\_id](#input\_net\_vpc\_id) | (required) The VPC ID to host the cluster in | `string` | n/a | yes |
| <a name="input_sm_vault_license_arn"></a> [sm\_vault\_license\_arn](#input\_sm\_vault\_license\_arn) | The ARN of the license secret in AWS Secrets Manager. Must be a Secrets Manager secret ARN (`arn:<partition>:secretsmanager:<region>:<account-id>:secret:<name>`). | `string` | n/a | yes |
| <a name="input_sm_vault_tls_ca_bundle"></a> [sm\_vault\_tls\_ca\_bundle](#input\_sm\_vault\_tls\_ca\_bundle) | (required) The ARN of the CA bundle secret in AWS Secrets Manager. Must be a Secrets Manager secret ARN (`arn:<partition>:secretsmanager:<region>:<account-id>:secret:<name>`). The secret may be stored base64-encoded or as plain PEM. Secret type should be plaintext. | `string` | n/a | yes |
| <a name="input_sm_vault_tls_cert_arn"></a> [sm\_vault\_tls\_cert\_arn](#input\_sm\_vault\_tls\_cert\_arn) | (required) The ARN of the signed TLS certificate secret in AWS Secrets Manager. Must be a Secrets Manager secret ARN (`arn:<partition>:secretsmanager:<region>:<account-id>:secret:<name>`). The secret may be stored base64-encoded or as plain PEM. Secret type should be plaintext. | `string` | n/a | yes |
| <a name="input_sm_vault_tls_cert_key_arn"></a> [sm\_vault\_tls\_cert\_key\_arn](#input\_sm\_vault\_tls\_cert\_key\_arn) | (required) The ARN of the signed TLS certificate's private key secret in AWS Secrets Manager. Must be a Secrets Manager secret ARN (`arn:<partition>:secretsmanager:<region>:<account-id>:secret:<name>`). The secret may be stored base64-encoded or as plain PEM. Secret type should be plaintext. | `string` | n/a | yes |
| <a name="input_vault_fqdn"></a> [vault\_fqdn](#input\_vault\_fqdn) | Fully qualified domain name to use for joining peer nodes and optionally DNS | `string` | n/a | yes |
| <a name="input_additional_package_names"></a> [additional\_package\_names](#input\_additional\_package\_names) | List of additional repository package names to install | `set(string)` | `[]` | no |
| <a name="input_asg_health_check_grace_period"></a> [asg\_health\_check\_grace\_period](#input\_asg\_health\_check\_grace\_period) | The amount of time to expire before the autoscaling group terminates an unhealthy node is terminated | `string` | `600` | no |
| <a name="input_asg_health_check_type"></a> [asg\_health\_check\_type](#input\_asg\_health\_check\_type) | Defines how autoscaling health checking is done | `string` | `"EC2"` | no |
| <a name="input_asg_node_count"></a> [asg\_node\_count](#input\_asg\_node\_count) | The number of nodes to create in the pool. | `number` | `6` | no |
| <a name="input_create_route53_vault_dns_record"></a> [create\_route53\_vault\_dns\_record](#input\_create\_route53\_vault\_dns\_record) | Boolean to create Route53 Alias Record for `vault_hostname` resolving to Load Balancer DNS name. If `true`, `route53_vault_hosted_zone_name` is also required. | `bool` | `false` | no |
| <a name="input_custom_startup_script_template"></a> [custom\_startup\_script\_template](#input\_custom\_startup\_script\_template) | Filename of a custom Vault Install script template to use in place of the built-in user\_data script. The file must exist within a directory named './templates' in your current working directory. | `string` | `null` | no |
| <a name="input_ec2_allow_ssm"></a> [ec2\_allow\_ssm](#input\_ec2\_allow\_ssm) | Boolean to attach the `AmazonSSMManagedInstanceCore` policy to the Vault instance role (`aws_iam_role.vault_iam_role`), allowing the SSM agent (if present) to function. | `bool` | `false` | no |
| <a name="input_ec2_os_distro"></a> [ec2\_os\_distro](#input\_ec2\_os\_distro) | Linux OS distribution type for EC2 instance. Choose from `al2023`, `ubuntu`, `rhel`, `centos`. | `string` | `"ubuntu"` | no |
| <a name="input_enable_cross_zone_load_balancing"></a> [enable\_cross\_zone\_load\_balancing](#input\_enable\_cross\_zone\_load\_balancing) | Enable cross-zone load balancing for the Network Load Balancer. | `bool` | `false` | no |
| <a name="input_enable_vault_cluster_port_listener"></a> [enable\_vault\_cluster\_port\_listener](#input\_enable\_vault\_cluster\_port\_listener) | Enable Network Load Balancer listener on port 8201 (Vault cluster port). When enabled, creates an additional listener and target group for the cluster port. | `bool` | `false` | no |
| <a name="input_friendly_name_prefix"></a> [friendly\_name\_prefix](#input\_friendly\_name\_prefix) | Name prefix to use when naming cloud resources | `string` | `"vault"` | no |
| <a name="input_health_check_deregistration_delay"></a> [health\_check\_deregistration\_delay](#input\_health\_check\_deregistration\_delay) | Amount time for Elastic Load Balancing to wait before changing the state of a deregistering target from draining to unused. The range is 0-3600 seconds. | `number` | `15` | no |
| <a name="input_health_check_interval"></a> [health\_check\_interval](#input\_health\_check\_interval) | Approximate amount of time, in seconds, between health checks of an individual target. The range is 5-300. | `number` | `5` | no |
| <a name="input_health_check_timeout"></a> [health\_check\_timeout](#input\_health\_check\_timeout) | Amount of time, in seconds, during which no response from a target means a failed health check. The range is 2–120 seconds. | `number` | `3` | no |
| <a name="input_iam_role_path"></a> [iam\_role\_path](#input\_iam\_role\_path) | Path for IAM entities | `string` | `"/"` | no |
| <a name="input_iam_role_permissions_boundary_arn"></a> [iam\_role\_permissions\_boundary\_arn](#input\_iam\_role\_permissions\_boundary\_arn) | The ARN of the policy that is used to set the permissions boundary for the role | `string` | `null` | no |
| <a name="input_load_balancing_scheme"></a> [load\_balancing\_scheme](#input\_load\_balancing\_scheme) | Type of load balancer to use (INTERNAL, EXTERNAL, or NONE) | `string` | `"INTERNAL"` | no |
| <a name="input_net_ingress_lb_cidr_blocks"></a> [net\_ingress\_lb\_cidr\_blocks](#input\_net\_ingress\_lb\_cidr\_blocks) | List of CIDR blocks to allow API access to Vault via Load Balancer. | `list(string)` | `[]` | no |
| <a name="input_net_ingress_lb_cluster_cidr_blocks"></a> [net\_ingress\_lb\_cluster\_cidr\_blocks](#input\_net\_ingress\_lb\_cluster\_cidr\_blocks) | List of CIDR blocks to allow cluster port (8201) access to Vault via Load Balancer. Only used when enable\_vault\_cluster\_port\_listener is true. Required when the cluster port listener is enabled. | `list(string)` | `null` | no |
| <a name="input_net_ingress_lb_security_group_ids"></a> [net\_ingress\_lb\_security\_group\_ids](#input\_net\_ingress\_lb\_security\_group\_ids) | List of security group IDs to allow API access to Vault via Load Balancer. | `list(string)` | `[]` | no |
| <a name="input_net_ingress_ssh_cidr_blocks"></a> [net\_ingress\_ssh\_cidr\_blocks](#input\_net\_ingress\_ssh\_cidr\_blocks) | List of CIDR blocks to allow SSH access to Vault instances. | `list(string)` | `[]` | no |
| <a name="input_net_ingress_ssh_security_group_ids"></a> [net\_ingress\_ssh\_security\_group\_ids](#input\_net\_ingress\_ssh\_security\_group\_ids) | List of security group IDs to allow SSH access to Vault instances. | `list(string)` | `[]` | no |
| <a name="input_net_ingress_vault_cidr_blocks"></a> [net\_ingress\_vault\_cidr\_blocks](#input\_net\_ingress\_vault\_cidr\_blocks) | List of CIDR blocks to allow API access to Vault instances. | `list(string)` | `[]` | no |
| <a name="input_net_ingress_vault_security_group_ids"></a> [net\_ingress\_vault\_security\_group\_ids](#input\_net\_ingress\_vault\_security\_group\_ids) | List of security group IDs to allow API access to Vault instances. | `list(string)` | `[]` | no |
| <a name="input_placement_group_partition_count"></a> [placement\_group\_partition\_count](#input\_placement\_group\_partition\_count) | The number of partitions for the placement group. This can only be set when `placement_group_strategy` is `partition`. | `number` | `null` | no |
| <a name="input_placement_group_spread_level"></a> [placement\_group\_spread\_level](#input\_placement\_group\_spread\_level) | The spread level for the placement group when `placement_group_strategy` is `spread`. Valid values are `host` and `rack`. | `string` | `"rack"` | no |
| <a name="input_placement_group_strategy"></a> [placement\_group\_strategy](#input\_placement\_group\_strategy) | The placement group strategy to use for the Vault nodes. Valid values are `cluster`, `partition`, and `spread`. | `string` | `"spread"` | no |
| <a name="input_resource_tags"></a> [resource\_tags](#input\_resource\_tags) | A map containing tags to assign to all resources | `map(string)` | `{}` | no |
| <a name="input_route53_vault_hosted_zone_is_private"></a> [route53\_vault\_hosted\_zone\_is\_private](#input\_route53\_vault\_hosted\_zone\_is\_private) | Boolean indicating if `route53_vault_hosted_zone_name` is a private hosted zone. | `bool` | `false` | no |
| <a name="input_route53_vault_hosted_zone_name"></a> [route53\_vault\_hosted\_zone\_name](#input\_route53\_vault\_hosted\_zone\_name) | Route53 Hosted Zone name to create `vault_hostname` Alias record in. Required if `create_route53_vault_dns_record` is `true`. | `string` | `null` | no |
| <a name="input_stickiness_enabled"></a> [stickiness\_enabled](#input\_stickiness\_enabled) | Enable sticky sessions by client IP address for the load balancer. | `bool` | `true` | no |
| <a name="input_systemd_dir"></a> [systemd\_dir](#input\_systemd\_dir) | Path to systemd directory for unit files | `string` | `"/lib/systemd/system"` | no |
| <a name="input_vault_default_lease_ttl_duration"></a> [vault\_default\_lease\_ttl\_duration](#input\_vault\_default\_lease\_ttl\_duration) | The default lease TTL expressed as a time duration in hours, minutes and/or seconds (e.g. `4h30m10s`) | `string` | `"1h"` | no |
| <a name="input_vault_dir_bin"></a> [vault\_dir\_bin](#input\_vault\_dir\_bin) | The bin directory for the Vault binary | `string` | `"/usr/bin"` | no |
| <a name="input_vault_dir_config"></a> [vault\_dir\_config](#input\_vault\_dir\_config) | The directory for Vault server configuration file(s) | `string` | `"/etc/vault.d"` | no |
| <a name="input_vault_dir_home"></a> [vault\_dir\_home](#input\_vault\_dir\_home) | The home directory for the Vault system user | `string` | `"/opt/vault"` | no |
| <a name="input_vault_dir_logs"></a> [vault\_dir\_logs](#input\_vault\_dir\_logs) | Path to hold Vault file audit device logs | `string` | `"/var/log/vault"` | no |
| <a name="input_vault_disable_mlock"></a> [vault\_disable\_mlock](#input\_vault\_disable\_mlock) | Disable the server from executing the `mlock` syscall | `bool` | `true` | no |
| <a name="input_vault_enable_ui"></a> [vault\_enable\_ui](#input\_vault\_enable\_ui) | Enable the Vault UI | `bool` | `true` | no |
| <a name="input_vault_group_name"></a> [vault\_group\_name](#input\_vault\_group\_name) | Name of group to own Vault files and processes | `string` | `"vault"` | no |
| <a name="input_vault_health_endpoints"></a> [vault\_health\_endpoints](#input\_vault\_health\_endpoints) | The status codes to return when querying Vault's sys/health endpoint | `map(string)` | <pre>{<br/>  "activecode": "200",<br/>  "drsecondarycode": "472",<br/>  "performancestandbycode": "473",<br/>  "perfstandbyok": "true",<br/>  "sealedcode": "503",<br/>  "standbycode": "429",<br/>  "standbyok": "true",<br/>  "uninitcode": "200"<br/>}</pre> | no |
| <a name="input_vault_max_lease_ttl_duration"></a> [vault\_max\_lease\_ttl\_duration](#input\_vault\_max\_lease\_ttl\_duration) | The max lease TTL expressed as a time duration in hours, minutes and/or seconds (e.g. `4h30m10s`) | `string` | `"768h"` | no |
| <a name="input_vault_plugin_urls"></a> [vault\_plugin\_urls](#input\_vault\_plugin\_urls) | (optional list) List of Vault plugin fully qualified URLs (example ["https://releases.hashicorp.com/terraform-provider-oraclepaas/1.5.3/terraform-provider-oraclepaas_1.5.3_linux_amd64.zip"] for deployment to Vault plugins directory) | `list(string)` | `[]` | no |
| <a name="input_vault_port_api"></a> [vault\_port\_api](#input\_vault\_port\_api) | The port the Vault API will listen on | `string` | `"8200"` | no |
| <a name="input_vault_port_cluster"></a> [vault\_port\_cluster](#input\_vault\_port\_cluster) | The port the Vault cluster port will listen on | `string` | `"8201"` | no |
| <a name="input_vault_raft_auto_join_tag"></a> [vault\_raft\_auto\_join\_tag](#input\_vault\_raft\_auto\_join\_tag) | A map containing a single tag which will be used by Vault to join other nodes to the cluster. If left blank, the module will use the first entry in `tags` | `map(string)` | `null` | no |
| <a name="input_vault_raft_performance_multiplier"></a> [vault\_raft\_performance\_multiplier](#input\_vault\_raft\_performance\_multiplier) | Raft performance multiplier value. Defaults to 5, which is the default Vault value. | `number` | `5` | no |
| <a name="input_vault_seal_awskms_key_arn"></a> [vault\_seal\_awskms\_key\_arn](#input\_vault\_seal\_awskms\_key\_arn) | The KMS key ID to use for Vault auto-unseal | `string` | `null` | no |
| <a name="input_vault_seal_awskms_region"></a> [vault\_seal\_awskms\_region](#input\_vault\_seal\_awskms\_region) | The region the KMS is in. Leave null if in the same region as everything else | `string` | `null` | no |
| <a name="input_vault_seal_type"></a> [vault\_seal\_type](#input\_vault\_seal\_type) | The seal type to use for Vault. With `shamir`, auto-unseal is disabled: every node, including nodes the Auto Scaling group creates or replaces, starts sealed and must be unsealed manually. | `string` | `"awskms"` | no |
| <a name="input_vault_snapshots_bucket_arn"></a> [vault\_snapshots\_bucket\_arn](#input\_vault\_snapshots\_bucket\_arn) | The ARN of the S3 bucket for auto-snapshots | `string` | `null` | no |
| <a name="input_vault_telemetry_config"></a> [vault\_telemetry\_config](#input\_vault\_telemetry\_config) | Enable telemetry for Vault | `map(string)` | `null` | no |
| <a name="input_vault_tls_cipher_suites"></a> [vault\_tls\_cipher\_suites](#input\_vault\_tls\_cipher\_suites) | TLS 1.2 cipher suites accepted by the Vault API listener. Leave `null` to keep Vault's built-in defaults. Has no effect on TLS 1.3 connections. The CNSA 1.0 suites are `TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384` and `TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384`. | `list(string)` | `null` | no |
| <a name="input_vault_tls_disable_client_certs"></a> [vault\_tls\_disable\_client\_certs](#input\_vault\_tls\_disable\_client\_certs) | Disable client authentication for the Vault listener. Must be enabled when tls auth method is used. | `bool` | `true` | no |
| <a name="input_vault_tls_enforce_strong_keys"></a> [vault\_tls\_enforce\_strong\_keys](#input\_vault\_tls\_enforce\_strong\_keys) | Stop the startup script before Vault starts when the TLS certificate, its chain or the CA bundle uses an algorithm below CNSA 1.0 (RSA keys under 3072 bits, EC curves other than P-384 or P-521, Ed25519 or Ed448 keys, SHA-1 or MD5 signatures), or when the private key does not match the certificate. When `false`, these findings are logged as warnings only. | `bool` | `false` | no |
| <a name="input_vault_tls_min_version"></a> [vault\_tls\_min\_version](#input\_vault\_tls\_min\_version) | Minimum TLS version accepted by the Vault API listener. Valid values are `tls12` and `tls13`. Leave `null` to keep Vault's built-in default. `tls13` is required for hybrid post-quantum key exchange. | `string` | `null` | no |
| <a name="input_vault_tls_require_and_verify_client_cert"></a> [vault\_tls\_require\_and\_verify\_client\_cert](#input\_vault\_tls\_require\_and\_verify\_client\_cert) | Require a client to present a client certificate that validates against system CAs | `bool` | `false` | no |
| <a name="input_vault_user_name"></a> [vault\_user\_name](#input\_vault\_user\_name) | Name of system user to own Vault files and processes | `string` | `"vault"` | no |
| <a name="input_vault_version"></a> [vault\_version](#input\_vault\_version) | The version of Vault to use | `string` | `"1.17.3+ent"` | no |
| <a name="input_vm_boot_disk_configuration"></a> [vm\_boot\_disk\_configuration](#input\_vm\_boot\_disk\_configuration) | The disk (EBS) configuration to use for the Vault nodes | <pre>object(<br/>    {<br/>      volume_type           = string<br/>      volume_size           = number<br/>      delete_on_termination = bool<br/>      encrypted             = bool<br/>    }<br/>  )</pre> | <pre>{<br/>  "delete_on_termination": true,<br/>  "encrypted": true,<br/>  "volume_size": 30,<br/>  "volume_type": "gp3"<br/>}</pre> | no |
| <a name="input_vm_ebs_kms_key_id"></a> [vm\_ebs\_kms\_key\_id](#input\_vm\_ebs\_kms\_key\_id) | The KMS key ID to use for launch template EBS block device mappings. Leave null to use the account default EBS KMS key. | `string` | `null` | no |
| <a name="input_vm_image_id"></a> [vm\_image\_id](#input\_vm\_image\_id) | Custom AMI ID for EC2 launch template. If specified, value of `ec2_os_distro` must coincide with this custom AMI OS distro. | `string` | `null` | no |
| <a name="input_vm_instance_type"></a> [vm\_instance\_type](#input\_vm\_instance\_type) | The machine type to use for the Vault nodes | `string` | `"m7i.large"` | no |
| <a name="input_vm_key_pair_name"></a> [vm\_key\_pair\_name](#input\_vm\_key\_pair\_name) | The machine SSH key pair name to use for the cluster nodes | `string` | `null` | no |
| <a name="input_vm_vault_audit_disk_configuration"></a> [vm\_vault\_audit\_disk\_configuration](#input\_vm\_vault\_audit\_disk\_configuration) | The disk (EBS) configuration to use for the Vault nodes | <pre>object(<br/>    {<br/>      volume_type           = string<br/>      volume_size           = number<br/>      delete_on_termination = bool<br/>      encrypted             = bool<br/>    }<br/>  )</pre> | <pre>{<br/>  "delete_on_termination": true,<br/>  "encrypted": true,<br/>  "volume_size": 50,<br/>  "volume_type": "gp3"<br/>}</pre> | no |
| <a name="input_vm_vault_data_disk_configuration"></a> [vm\_vault\_data\_disk\_configuration](#input\_vm\_vault\_data\_disk\_configuration) | The disk (EBS) configuration to use for the Vault nodes | <pre>object(<br/>    {<br/>      volume_type           = string<br/>      volume_size           = number<br/>      volume_iops           = number<br/>      volume_throughput     = number<br/>      delete_on_termination = bool<br/>      encrypted             = bool<br/>    }<br/>  )</pre> | <pre>{<br/>  "delete_on_termination": true,<br/>  "encrypted": true,<br/>  "volume_iops": 3000,<br/>  "volume_size": 100,<br/>  "volume_throughput": 125,<br/>  "volume_type": "gp3"<br/>}</pre> | no |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_crypto_inventory"></a> [crypto\_inventory](#output\_crypto\_inventory) | Cryptographic settings and key/certificate references used by this deployment (no secret values). |
| <a name="output_vault_cli_config"></a> [vault\_cli\_config](#output\_vault\_cli\_config) | Environment variables to configure the Vault CLI |
| <a name="output_vault_cluster_listener_arn"></a> [vault\_cluster\_listener\_arn](#output\_vault\_cluster\_listener\_arn) | ARN of the Vault cluster port (8201) listener |
| <a name="output_vault_cluster_target_group_arn"></a> [vault\_cluster\_target\_group\_arn](#output\_vault\_cluster\_target\_group\_arn) | ARN of the Vault cluster port (8201) target group |
| <a name="output_vault_load_balancer_name"></a> [vault\_load\_balancer\_name](#output\_vault\_load\_balancer\_name) | The DNS name of the load balancer. |
| <a name="output_vault_load_balancer_security_group_id"></a> [vault\_load\_balancer\_security\_group\_id](#output\_vault\_load\_balancer\_security\_group\_id) | The ID of the load balancer security group. Allow ingress to this group on 8200 (or specified `var.vault_port_api`) to access Vault through the LB. |
<!-- END_TF_DOCS -->
