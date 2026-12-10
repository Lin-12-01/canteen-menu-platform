# canteen-menu platform — CSS4005 Final Project (GCP)

**Karim Asimov (S23067545), CSS4005-ENG-2 · Narxoz University**

A production-style cloud platform for a small **canteen menu** service (dishes with descriptions, prices and
photos). The app itself is the course's FastAPI `campus-app`; the project is everything around it:
Terraform, GKE, a self-hosted MySQL pair, storage, secrets, CI/CD, monitoring, drills and cost control —
all shaped by my personal variant.

| Variant | Value |
|---|---|
| theme / prefix | Canteen menu / `ci-karim-assimov-5235` |
| VPC | `10.55.0.0/16` |
| traffic | scheduled-peaks (breakfast + lunch) |
| RPO / RTO | 4 h / 1 h |
| budget | $15 / month |
| DB | MySQL, self-hosted (primary + replica), no ClickHouse |
| cluster | managed-k8s-if-credits → **GKE** |
| HPA / alerts | CPU 70 % / CPU > 60 %, 5xx > 10 per min |
| passwords | ≥ 14 chars, symbol required |
| backups | 30 days |

![architecture](docs/architecture.png)

## What runs where

- **Edge:** global external Application Load Balancer, static IP, HTTPS (TLS ≥ 1.2, self-signed — no domain),
  HTTP→HTTPS redirect, health checks on `/readyz`.
- **App tier:** GKE Standard, zonal control plane, private nodes in `europe-west1-b` + `-c`, Workload Identity,
  Dataplane V2. Deployment spread across zones, HPA 70 %, PDB, CronJobs that pre-scale for meal peaks,
  cluster autoscaler 2→3 nodes.
- **DB tier:** MySQL 8.0 on two VMs (one instance template + startup script), async GTID replication over TLS,
  separate data disks, snapshots every 4 h (30 d), mysqldump every 4 h to GCS, scripted failover.
- **Security:** no public IPs on VMs/nodes, IAP-only SSH, firewall rules chained by tag/SA + a deny-by-default
  firewall policy on the DB subnet, least-privilege service accounts, Secret Manager, keyless CI (WIF).
- **Ops:** Managed Prometheus + Ops Agent, dashboard and 6 alert policies as code, JSON logs traced by `request_id`
  from the LB to the pod, budget alert.

## Repository map

```
app/                     FastAPI service (+ signed-URL endpoint, LB trace id in logs)
tests/                   unit tests + variant / password-policy / manifest tests
infra/bootstrap/         one-time: state bucket, Artifact Registry, CI identity (WIF), budget
infra/envs/prod/         the platform; terraform.tfvars = my variant (no secrets)
infra/modules/           network · security · storage · gke · database · monitoring
k8s/rbac|platform|app/   Kubernetes manifests (rendered from k8s/platform.env)
scripts/                 deploy, rollback, k8s bootstrap, seeding, evidence, teardown
scripts/drills/          node / zone / self-healing / DB failover / restore / roles / network tests
loadtest/                k6 lunch-peak scenario
docs/                    REPORT.md, RUNBOOK.ru.md (step-by-step), ADRs, diagram, evidence/
.github/workflows/       ci.yml (lint→test→scan→build→push→deploy), rollback.yml
```

## Deploy (short version — full guide: [docs/RUNBOOK.ru.md](docs/RUNBOOK.ru.md))

```bash
gcloud auth login && gcloud auth application-default login
make bootstrap-tf                 # once: APIs, state bucket, registry, CI identity, budget
./scripts/set-github-vars.sh true # GitHub Actions variables (identifiers, not secrets)
make apply                        # platform (~20 min)
./scripts/k8s-bootstrap.sh        # namespace, RBAC, DB endpoint (human admin)
gh workflow run ci --ref main     # build → scan → push → deploy
./scripts/seed-menu.sh            # today's menu
./scripts/teardown.sh             # ALWAYS after a session (budget $15)
```

Local development (MySQL like production): `cp .env.example .env`, switch `DB_URL` to the MySQL line,
`docker compose --profile mysql up --build`.

## Lessons learned

- GCP firewall source tags/service accounts do not match pod alias IPs → DB access is defined by the pod range,
  backed by a deny-by-default firewall policy evaluated before the VPC rules.
- Splitting Terraform into a long-lived bootstrap and a disposable platform makes destroy/apply safe (state, registry,
  CI identity survive) and keeps the bill tiny.
- A selector-less Service + EndpointSlice turns DB failover into a one-line patch, measurable against the RTO.

Built with help from an AI assistant (Claude) for drafting; every file is reviewed and explained in the report.
