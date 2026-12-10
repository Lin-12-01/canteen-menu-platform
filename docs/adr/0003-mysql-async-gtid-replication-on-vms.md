# ADR-0003 — Database: self-hosted MySQL 8.0, primary + async GTID replica on VMs

- Status: accepted · Date: 2026-12-07 · Variant: `db_engine = mysql`, `rpo = 4 h`, `rto = 1 h`

## Context
Managed databases (Cloud SQL) are forbidden; the DB must not run inside Kubernetes;
primary and replica must be in different zones; RPO 4 h, RTO 1 h.

## Decision
- Two `e2-small` Ubuntu 24.04 VMs from **one instance template**, role set by metadata:
  primary `10.55.8.10` (zone b), replica `10.55.8.11` (zone c).
- **Asynchronous GTID replication** (`SOURCE_AUTO_POSITION=1`) over **TLS** (`REQUIRE SSL`),
  replica `super_read_only=ON`.
- Data on a **separate pd-balanced disk** (bind-mounted to `/var/lib/mysql`).
- Backups: disk **snapshots every 4 h** (schedule policy, 30-day retention) **+**
  `mysqldump` every 4 h to `gs://…-backups` (30-day lifecycle).
- The app reaches the DB through a selector-less Service `mysql-primary` whose
  EndpointSlice holds the primary's IP → **failover = patch one address**.
- Manual, scripted failover (`scripts/drills/db-failover.sh`).

## Alternatives considered
| Option | Why not |
|---|---|
| Semi-synchronous replication | RPO≈0, but every commit waits for the other zone; overkill for RPO 4 h and adds latency |
| Group Replication / InnoDB Cluster (3 nodes) | automatic failover, but needs 3 VMs + MySQL Router → over budget and much more to operate |
| Orchestrator / ProxySQL auto-failover | more moving parts than a 1-hour RTO requires |
| MySQL as a StatefulSet in GKE | explicitly penalised (R7 capped) |

## Consequences
- + RPO: async lag is seconds; worst case (both nodes lost) = last snapshot/dump ≤ 4 h.
- + RTO: measured failover is in seconds–minutes (drill), far below 1 h.
- − Failover is manual (a human runs a script) and fail-back means rebuilding the old
  primary; documented in the runbook. Split-brain is avoided because the old primary is
  stopped/rebuilt, never re-enabled as writable.
