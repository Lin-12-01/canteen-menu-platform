# ADR-0004 — Ingress path: GKE Ingress → global external Application LB → NEGs

- Status: accepted · Date: 2026-12-07

## Context
Traffic must enter through a cloud LB spanning two zones, on 80/443 only, with health
checks on `/readyz`, and the app must accept traffic only from the LB.

## Decision
`Ingress` (class `gce`) with a Terraform-reserved global static IP, a pre-shared TLS
certificate and a `FrontendConfig` (HTTP→HTTPS redirect, `MODERN` TLS ≥ 1.2 policy).
The `Service` uses **container-native load balancing** (NEG): the LB sends traffic straight
to pod IPs in both zones. A `BackendConfig` sets the LB health check to `GET /readyz:8000`,
20 s connection draining and 100 % request logging.

## Alternatives considered
| Option | Why not |
|---|---|
| `Service type: LoadBalancer` (L4 passthrough NLB) | no HTTP health check on `/readyz`, no TLS termination/redirect, no request logs with trace ids |
| Gateway API (`gke-l7-global-external-managed`) | newer and fine, but Ingress is what the course covered and is simpler to explain |
| Regional external ALB | needs a proxy-only subnet; the global ALB gives anycast + Google-managed frontend |

## Consequences
- + LB health checks remove a pod as soon as `/readyz` fails (DB down → 503).
- + NEG readiness gates + `preStop: sleep 15` + `maxUnavailable: 0` → zero failed requests
  during rolling updates (shown by the probe in the CI/rollback evidence).
- − Two global forwarding rules (80 and 443) are the largest fixed cost of the platform
  (~$0.05/h); see cost optimizations.
