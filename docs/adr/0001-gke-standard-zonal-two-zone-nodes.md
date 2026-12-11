# ADR-0001 — Kubernetes: GKE Standard, zonal control plane, nodes in two zones

- Status: accepted · Date: 2026-12-07 · Variant field: `cluster = managed-k8s-if-credits`

## Context
The variant allows a managed cluster *if* credits exist. I use a new GCP account with the
$300 / 90-day Free Trial credit. The budget cap is **$15/month**, the app tier must span
**two zones**, and the database must stay on VMs (not in the cluster).

## Decision
GKE **Standard**, **zonal** control plane in `europe-west1-b`, one node pool with nodes in
`europe-west1-b` **and** `europe-west1-c` (`node_locations`), `e2-standard-2` nodes (first `e2-medium`: after GKE system pods
there was no CPU left for a second app pod → changed in place), cluster autoscaler bounded at 2 nodes
(`BALANCED`) because the Free Trial quota is 8 vCPU (2×2 nodes + 2×2 DB VMs), private nodes, Workload Identity, Dataplane V2,
release channel REGULAR with auto-upgrade/auto-repair.

## Alternatives considered
| Option | Why not |
|---|---|
| GKE **regional** cluster (3 control-plane zones) | best control-plane HA, but the management fee ($0.10/h ≈ $73/mo) is only waived for one *zonal or Autopilot* cluster → breaks the $15 cap |
| GKE **Autopilot** | fee waived too, but no node pool / node VM to drain or delete → the node- and zone-failure drills and node-level scaling policy can't be shown |
| k3s on autoscaled VMs | free control plane, but I would own etcd, upgrades, the cloud LB integration and cert rotation — the variant says managed if credits exist |

## Consequences
- + Worker nodes and pods survive the loss of one zone (pods are spread with a hard
  `topologySpreadConstraint` on `topology.kubernetes.io/zone`).
- − The control plane lives only in zone b: if zone b fails, running pods keep serving
  but I cannot `kubectl apply` until it returns. Accepted for a course budget;
  a regional cluster is the fix in a real deployment.
- + Google patches the control plane and nodes (shared responsibility — see report §2.2).
