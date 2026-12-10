# ADR-0005 — TLS: self-signed certificate on the LB (no domain)

- Status: accepted · Date: 2026-12-07

## Context
HTTPS is required on the LB. A Google-managed certificate needs a domain I control; I
don't own one and buying one is outside the $15 budget.

## Decision
Terraform generates an ECDSA P-256 key and a **self-signed certificate** (90 days) whose
SAN contains the LB's static IP and `<ip>.nip.io`, uploads it as a
`google_compute_ssl_certificate`, and the Ingress uses it as a pre-shared cert. TLS ≥ 1.2
(`MODERN` SSL policy) and HTTP → HTTPS 301 redirect are enforced.

## Alternatives considered
| Option | Why not |
|---|---|
| Google-managed cert (`ManagedCertificate`) | needs a real domain with an A record → would be my first choice with a domain |
| Let's Encrypt via cert-manager + nip.io | LE rate-limits nip.io heavily; another controller to run |
| HTTP only | fails the requirement |

## Consequences
- Traffic **is encrypted**, but browsers show *"Your connection is not private"* because no
  public CA vouches for the certificate (identity not verified). Clients must use `-k` /
  `insecureSkipTLSVerify` (load test).
- The private key lives only in the Terraform state (private, versioned GCS bucket) and in
  the LB; it is never in git.
- With a domain: swap the `pre-shared-cert` annotation for a `ManagedCertificate` — no other
  change.
