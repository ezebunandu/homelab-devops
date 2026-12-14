# HashiCorp CI incident precautions (December 2026)

HashiCorp published HCSEC-2026-64 after identifying potentially malicious activity in HashiCorp CI systems on 2026-12-05. While HashiCorp investigates and rotates affected credentials, treat new HashiCorp Terraform provider and product releases as temporarily frozen for this repo.

Reference: <https://discuss.hashicorp.com/t/hcsec-2026-64-security-update-regarding-hashicorp-ci-systems/78844>

## Repo policy until remediation is confirmed

- Do not run `terraform init -upgrade` for modules using HashiCorp providers.
- Do not accept automated HashiCorp provider upgrades.
- Keep `.terraform.lock.hcl` files committed for Terraform root modules so provider versions and checksums remain stable.
- Prefer exact pins for HashiCorp providers during the incident response window.
- Before adopting a post-incident HashiCorp release, confirm remediation status through HashiCorp's official advisory channels and verify matching registry, tag, changelog, and announcement signals.

## Current defensive pins

The following HashiCorp providers are pinned exactly in affected root modules:

- `hashicorp/vault` `= 4.8.0`
- `hashicorp/null` `= 3.2.4` where used

Affected modules with committed dependency lock files:

- `terraform/grafana-alerts/`
- `terraform/grafana-cloud/`
- `terraform/pve-observability/`
- `terraform/tailscale/`
