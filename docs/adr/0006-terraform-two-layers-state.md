# ADR-0006 — Terraform layout: long-lived bootstrap + disposable platform

- Status: accepted · Date: 2026-12-07

## Context
The platform must be destroyed and rebuilt (reproducibility, cost), but some things must
survive a rebuild: the state itself, the image registry, and CI's identity (Workload
Identity pools are soft-deleted for 30 days, so re-creating one with the same ID fails).

## Decision
- `infra/bootstrap` (applied once, local state, gitignored): APIs, **state bucket**
  (versioned, private, uniform access), **Artifact Registry** (immutable tags),
  **WIF pool/provider + CI service account**, **budget** at $15 with 50/80/90/100 % alerts.
- `infra/envs/prod` (GCS backend with native locking): network, security/IAM, storage,
  GKE, database, monitoring — six modules under `infra/modules/`.
- All variant values in one `terraform.tfvars` (no secrets); CI runs `fmt -check` and
  `validate` on both roots, plus Trivy IaC scanning.

## Alternatives considered
| Option | Why not |
|---|---|
| One root module for everything | `destroy` would delete the registry, the state bucket and CI identity |
| Bootstrap with `gcloud` commands only | not reviewable/declarative, harder to tear down cleanly |
| Terraform Cloud remote state | another account/vendor; GCS is free at this size |

## Consequences
- + `terraform destroy && terraform apply` of prod is repeatable (timed in the report).
- − The bootstrap state is a local file on my laptop. It holds no secrets, and it can be
  migrated into the bucket (`terraform init -migrate-state`) if needed.
- Secrets: passwords are generated with `random_password` → they exist in the **prod state**.
  The state bucket is private (only my user), versioned and encrypted; outputs never expose
  them.
