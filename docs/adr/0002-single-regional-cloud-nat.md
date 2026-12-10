# ADR-0002 — Egress: one shared Cloud NAT for the private tiers

- Status: accepted · Date: 2026-12-07 · Variant field: `monthly_budget_usd = 15`

## Context
GKE nodes and MySQL VMs have **no public IPs**. They still need outbound internet for
`apt`, the Ops Agent repository and Docker Hub images. The assignment allows one shared NAT
if an ADR explains the trade-off.

## Decision
One **Cloud Router + Cloud NAT** in `europe-west1`, serving only the `app` and `db`
subnets (not the public tier), auto-allocated NAT IPs, error logging on.
**Private Google Access** is on for all subnets, so Artifact Registry, Secret Manager,
GCS, Logging and Monitoring traffic never goes through NAT.

## Alternatives considered
| Option | Why not |
|---|---|
| One NAT per zone (AWS style) | not needed on GCP: Cloud NAT is a *regional, software-defined* service, not a VM/appliance in one zone, so it is not a single-zone failure point |
| Public IPs on nodes/VMs + tight firewall | cheaper by a few cents but exposes SSH/MySQL surfaces; contradicts "no internet-facing SSH" |
| No egress at all | VMs could not install MySQL/patches at boot |

## Consequences
- + No zone SPOF, ~$0.0014/VM-hour + $0.045/GB — negligible next to the LB.
- + Google API traffic (image pulls, secrets, backups) stays on Google's network (PGA).
- − All private egress shares the auto-allocated NAT IPs; not an issue at this scale.
