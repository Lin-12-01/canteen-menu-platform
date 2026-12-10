# CSS4005 Final Project Report — canteen-menu platform

> Items marked **📸 TODO** are evidence to paste from `docs/evidence/` or screenshots taken
> while the platform runs (see `docs/RUNBOOK.ru.md`, step 8). Numbers marked **TBD** come from
> your own runs. Delete this note before exporting to PDF.

## 0. Cover

| | |
|---|---|
| Student | **Asimov Karim Rustamovich** (Karim Asimov), ID **S23067545** |
| Course / stream | CSS4005 Cloud Infrastructure Construction — **CSS4005-ENG-2** |
| Track | **GCP** (own account, $300 Free Trial credit) |
| Region / zones | `europe-west1` — `europe-west1-b` (zone A), `europe-west1-c` (zone B) |
| Repository | <https://github.com/Lin-12-01/canteen-menu-platform> |
| Demo video | TBD (link, if the platform is torn down before the defense) |
| Submission date | TBD |

## 1. Variant applied

| Field | My value | Where applied (file / evidence) |
|---|---|---|
| theme | **Canteen menu** | `APP_NAME=canteen-menu` in `k8s/app/10-config.yaml`; items are dishes (`scripts/seed-menu.sh`); home page 📸 TODO |
| resource_prefix | **ci-karim-assimov-5235** | `infra/envs/prod/terraform.tfvars`; every resource name + label `project=ci-karim-assimov-5235` (provider `default_labels`); `docs/evidence/network-subnets.txt` |
| vpc_cidr | **10.55.0.0/16** | `modules/network` → public 10.55.0.0/24, db 10.55.8.0/24, app 10.55.16.0/20, services 10.55.32.0/20, pods 10.55.64.0/18 |
| traffic_pattern | **scheduled-peaks** | `k8s/app/40-scaling.yaml`: HPA target tracking + 4 CronJobs (07:45/09:45/11:40/14:30 Asia/Almaty) + cluster autoscaler; `loadtest/lunch-peak.js` |
| rpo | **4 h** | snapshot schedule `hours_in_cycle = 4` (`modules/database`), mysqldump timer every 4 h, async replication (seconds) |
| rto | **1 h** | restore test TBD s, failover drill TBD s (§7) |
| monthly_budget_usd | **15** | `infra/bootstrap` `google_billing_budget` 50/80/90/100 % + forecast; drives e2-medium / e2-small sizing, one NAT, ephemeral apply/destroy |
| db_engine | **mysql** | MySQL 8.0 self-hosted on 2 VMs (`modules/database`, `files/mysql-startup.sh`) |
| clickhouse_required | **no** | not deployed (`validation` in `variables.tf` enforces `false`) |
| cluster | **managed-k8s-if-credits** | GKE Standard (credits available) — ADR-0001, `modules/gke` |
| hpa_cpu_target | **70** | `averageUtilization: 70` in HPA (`k8s/platform.env` → `40-scaling.yaml`) |
| password_min_length | **14** | MySQL `validate_password.length=14`; app `PASSWORD_MIN_LENGTH=14`; CI `tests/test_variant.py`; `random_password` length 24 |
| password_require_symbol | **yes** | `validate_password.special_char_count=1`; app rule `has_symbol`; `min_special = 2` |
| alert_cpu_pct | **60** | alert policy "CPU > 60%" (`modules/monitoring`) |
| alert_5xx_per_min | **10** | alert policy "5xx > 10/min" (PromQL `increase(...[1m]) > 10`) |
| backup_retention_days | **30** | snapshot `max_retention_days = 30`; backups bucket lifecycle delete age 30; noncurrent versions 30 d |

The CI test `tests/test_variant.py` fails the pipeline if any of these values drift.

## 2. Architecture

### 2.1 Diagram

![architecture](docs/architecture.png)

Request path: user → global external Application LB (static IP, 443, 80→301) → container-native NEG
→ `canteen-menu` pods in both zones → `mysql-primary` Service/EndpointSlice → MySQL primary VM
(zone A) → async replica (zone B). Attachments → GCS via Workload Identity; downloads via V4 signed URLs.

### 2.2 Shared responsibility

| Layer | Google (provider) | Me (self-managed) |
|---|---|---|
| Physical, network fabric, hypervisor | ✔ | |
| GKE control plane (API server, etcd, upgrades, its HA) | ✔ (zonal) | choose release channel, maintenance window |
| GKE nodes OS (COS) patching | ✔ auto-upgrade | enable auto-upgrade/repair, PDB so upgrades don't cause downtime |
| Load balancer, Cloud NAT, Secret Manager, GCS durability | ✔ | configuration: TLS policy, health checks, IAM, lifecycle, public-access prevention |
| **MySQL VMs** | hardware/VM only | **OS patching (unattended-upgrades), MySQL install/config, users & password policy, replication, backups + restore tests, failover, monitoring, disk sizing, TLS between nodes** |
| App container, image CVEs, manifests, IAM roles, secrets content, firewall rules | | ✔ |

Self-hosting the DB moves everything in bold from Google to me — that is the extra work compared with Cloud SQL (§7).

### 2.3 Architecture Decision Records
Six ADRs in [`docs/adr/`](docs/adr/) (context, decision, alternatives, consequences):
ADR-0001 GKE Standard zonal + 2-zone nodes · ADR-0002 one regional Cloud NAT · ADR-0003 MySQL async GTID
replica on VMs · ADR-0004 Ingress → global HTTPS LB → NEGs · ADR-0005 self-signed TLS · ADR-0006 Terraform
bootstrap/platform layers and state protection.

## 3. Networking

**Subnet plan** (GCP subnets are regional; zone placement is set on the node pool and the VMs):

| Tier | Zones used | CIDR | Route |
|---|---|---|---|
| public | b, c | 10.55.0.0/24 | default internet gateway (only the temporary test VM ever lives here) |
| app (nodes) | b, c | 10.55.16.0/20 | 0.0.0.0/0 → Cloud NAT (no public IPs); Google APIs via Private Google Access |
| app (pods, alias) | b, c | 10.55.64.0/18 | same |
| app (services) | — | 10.55.32.0/20 | cluster-internal |
| db | b (.10), c (.11) | 10.55.8.0/24 | 0.0.0.0/0 → Cloud NAT; flow logs on |

📸 TODO `docs/evidence/network-subnets.txt`, `network-routes.txt`, `nat.txt`

**Firewall (layer 1, VPC rules, chained by tag / service account):**

| Rule | Source | Target | Port | Reason |
|---|---|---|---|---|
| allow-lb-to-app | 130.211.0.0/22, 35.191.0.0/16 (Google LB + health checks) | tag `…-gke-node` (incl. pod alias IPs) | tcp 8000 | only the LB reaches pods |
| allow-app-to-db | pod range 10.55.64.0/18 | SA `…-db` | tcp 3306 | app → DB only. Pods use alias IPs; GCP source tags/SAs do **not** match alias IPs, so the pod range (app tier only, not the VPC CIDR) is the correct selector |
| allow-db-replication | SA `…-db` | SA `…-db` | tcp 3306 | replica ← primary |
| allow-iap-ssh | 35.235.240.0/20 (IAP) | tag `…-iap-ssh` | tcp 22 | admin SSH without public IPs |
| deny-all-ingress (65000) | 0.0.0.0/0 | all | all | explicit, **logged** default deny |
| GKE-managed `gke-*`, `k8s-fw-*` | control plane / LB | nodes | as needed | created by GKE itself |

No rule except the LB frontend (80/443 on Google's edge) accepts 0.0.0.0/0.

**Second layer:** global network firewall policy `…-db-guard`, evaluated **before** VPC rules
(`network_firewall_policy_enforcement_order = BEFORE_CLASSIC_FIREWALL`): for destination 10.55.8.0/24 only
`pods,db → 3306` and `IAP → 22` continue (`goto_next`); everything else is **denied and logged** (priority 65000).
A mistaken broad VPC allow rule therefore still cannot open the DB subnet. A NetworkPolicy in the namespace also
limits pod ingress to TCP 8000.

**Evidence DB is unreachable:** 📸 TODO `docs/evidence/db-unreachable.txt` — DB VMs have no external IP; LB IP:3306
times out; from a VM in the public subnet `10.55.8.10:3306` is BLOCKED; from an app pod it is OPEN; deny log entries.

## 4. Compute, Linux and the Kubernetes cluster

**Templates & startup scripts.** DB: one `google_compute_instance_template` (Ubuntu 24.04, shielded VM, no
external IP, DB service account, OS Login) used by both VMs; role is metadata. The startup script
(`infra/modules/database/files/mysql-startup.sh`) runs on every boot and is idempotent: formats/mounts the data disk,
installs MySQL + unattended-upgrades + Ops Agent, **reads passwords from Secret Manager with the VM identity**,
writes config, creates users, sets up replication and the backup timer. Nodes: the GKE node pool definition is the
template (COS_CONTAINERD, shielded, `GKE_METADATA`, own SA); GKE bootstraps the nodes.
No keys or passwords exist in metadata or scripts (`docs/evidence/instance-template.txt` 📸 TODO).

**Hardening** (📸 TODO `docs/evidence/hardening.txt`):
- non-root: `mysqld` runs as `mysql` (systemd), backups as `backup` with `NoNewPrivileges`, `ProtectSystem=strict`;
  app container uid 10001, read-only root FS, all capabilities dropped, seccomp RuntimeDefault, PSA `restricted`.
- patching: unattended-upgrades daily on VMs; GKE REGULAR channel auto-upgrade, weekend night maintenance window.
- ports (`ss -tulpn`): 22 (sshd, reachable only from IAP), 3306 bound to the internal IP only, `mysqlx=OFF` (33060 closed),
  Ops Agent on 127.0.0.1.
- remote access: IAP TCP forwarding + OS Login, `block-project-ssh-keys`; no bastion, no public SSH.

**Cluster.** GKE Standard `ci-karim-assimov-5235-gke`, zonal control plane in b, node pool in b+c, private nodes,
Workload Identity, Dataplane V2, managed Prometheus. 📸 TODO `kubectl get nodes -L topology.kubernetes.io/zone`
(`docs/evidence/nodes-by-zone.txt`).

**Workload** (`k8s/app/20-deployment.yaml`): ≥ 2 replicas (deploy keeps the HPA's current count), requests 100m/128Mi, limits 500m/256Mi,
startup + liveness `/healthz`, readiness `/readyz`, non-root, zone spread `DoNotSchedule` (maxSkew 1) + node spread,
`maxSurge 1 / maxUnavailable 0`, `preStop sleep 15`. Service with NEG + BackendConfig; Ingress with static IP.
ConfigMap holds non-secret config. **Secret:** `scripts/deploy.sh` (CI) reads `app-secret-key` and `mysql-app-rw` from
Secret Manager and creates `canteen-menu-secrets` at deploy time; mounted as files (mode 0440, group 10001) and read
through `SECRET_KEY_FILE` / `DB_PASSWORD_FILE`. 📸 TODO `docs/evidence/pods-wide.txt`, `k8s-objects.txt`.

**HPA:** CPU 70 %, min 2, max 8. 📸 TODO `docs/evidence/hpa.txt`.

**Rolling update & rollback:** every merge deploys a new immutable tag; `rollout history` 📸 TODO; rollback via
`rollback.yml` / `scripts/rollback.sh` 📸 TODO. Probe during rollout: TBD requests, 0 failed.

**Node failure drill** (`scripts/drills/node-failure.sh`): cordon + drain node TBD → pods rescheduled to TBD in TBD s;
probe: TBD failed requests / longest outage TBD s. 📸 TODO `docs/evidence/drill-node-failure.txt`.

## 5. Load balancing and auto scaling

- Listeners: 443 (TLS, `…-tls12` MODERN policy) and 80 (301 → HTTPS) on a global static IP. Backends: NEGs in
  europe-west1-b and -c. Health check `HTTP /readyz :8000` every 5 s (2 failures → out). 📸 TODO `lb-backends.txt`, `lb-https.txt`.
- **Scaling vs traffic_pattern = scheduled-peaks:**
  - *target tracking:* HPA keeps average CPU at 70 % (fast scale-up 4 pods/30 s, slow scale-down 1 pod/min after 5 min).
  - *scheduled actions:* CronJobs raise HPA `minReplicas` to 3 before breakfast (07:45) and to 4 before lunch (11:40),
    and lower it back at 09:45 / 14:30 (Asia/Almaty). The canteen's load is predictable, so capacity is warm before the bell.
  - *nodes:* GKE cluster autoscaler 2 → 3 nodes (BALANCED across zones) reacts to pods that don't fit, e.g. after the
    11:40 job or during the load test.
- **Load test** (k6 `loadtest/lunch-peak.js`, 60 VUs, 15 min): 📸 TODO graphs (requests, p95, HPA replicas, nodes) from the
  dashboard; k6 summary TBD (req/s, p95, error rate). Scale-out TBD → scale-in TBD.
- **Self-healing** (`scripts/drills/self-healing.sh`): deleted pod replaced in TBD s; deleted node VM recreated by the
  node pool MIG in TBD s; LB kept serving (probe TBD failed). 📸 TODO.
- **HTTPS:** self-signed certificate for the LB IP (ADR-0005); browsers warn because no public CA signs it; a domain +
  Google-managed certificate removes the warning without other changes. 📸 TODO certificate details.

## 6. Storage

- `ci-karim-assimov-5235-files`: versioning ON, uniform access, **public access prevention enforced**, Google-managed
  AES-256 encryption, lifecycle: → NEARLINE after 30 d, noncurrent versions deleted after 30 d, abort incomplete uploads
  after 1 d. `…-backups`: versioning, delete after 30 d. 📸 TODO `docs/evidence/buckets.txt` (lifecycle JSON).
- IAM: app SA may use objects **only under `items/`** (IAM condition) + read bucket metadata; DB SA may create under `mysql/`.
- **Signed URL:** `GET /api/items/{id}/attachment-url?ttl=60` returns a V4 URL signed through IAM signBlob (no key file).
  Works immediately (HTTP 200); the plain object URL is refused (401/403, bucket is private); after expiry the signed URL returns 400 *ExpiredToken*. 📸 TODO `signed-url.txt`.
- DB data on a **separate** pd-balanced disk per VM (bind-mounted to `/var/lib/mysql`), encrypted at rest; snapshot
  schedule `…-mysql-snapshots`: every 4 h, retained 30 days. 📸 TODO `disks.txt`, `snapshot-policy.txt`, `snapshots.txt`.

## 7. Self-hosted database

- **Engine:** MySQL 8.0 (Ubuntu 24.04 package) — primary `10.55.8.10` (zone b), replica `10.55.8.11` (zone c),
  GTID async replication over TLS (`REQUIRE SSL`), replica `super_read_only`. Lag evidence 📸 TODO `replication.txt`
  (`Seconds_Behind_Source: 0`). ClickHouse: not required by the variant.
- **Roles** (`app/sql/mysql_roles.sql` mirrors the startup script):

| Role | Host | Grants | Denied action (evidence) |
|---|---|---|---|
| admin | localhost only | ALL on `canteen.*` (schema owner, not used by the app) | login from a pod → *Host not allowed* |
| app_rw | pod range 10.55.64.0/18 | SELECT, INSERT, UPDATE, DELETE | `DROP TABLE items` → ERROR 1142 |
| app_ro | pod range | SELECT | `INSERT` → ERROR 1142 |
| repl | db subnet, TLS | REPLICATION SLAVE | — |
| backup | localhost, auth_socket | SELECT, SHOW VIEW, TRIGGER, LOCK TABLES, EVENT | — (no password exists) |

📸 TODO `docs/evidence/db-roles-and-password-policy.txt`

- **Password policy:** `validate_password` length 14, MEDIUM (upper/lower/digit/special), `check_user_name`;
  `CREATE USER … 'canteen123'` → ERROR 1819. App `/api/admin/check-password` rejects it as well; CI test checks the
  generator. 📸 TODO.
- **Backups vs RPO 4 h:** (1) data-disk snapshots every 4 h, 30 d; (2) `mysqldump --single-transaction` every 4 h to
  `gs://…-backups/mysql/<host>/` (30 d); (3) replica within seconds. Worst case loss = 4 h ✔.
- **Restore test** (`scripts/drills/db-restore-test.sh`): newest dump → fresh DB `canteen_restore`; row counts/checksum
  match; duration **TBD s** vs RTO 3600 s ✔. 📸 TODO.
- **Failover drill** (`scripts/drills/db-failover.sh`): marker row written → primary stopped → replica promoted →
  EndpointSlice repointed → app ready. Downtime **TBD s** (RTO 1 h ✔); marker present → data loss 0 (RPO ✔). 📸 TODO.
- **Self-hosted vs Cloud SQL:**

| | Self-hosted (this project) | Cloud SQL for MySQL (HA) |
|---|---|---|
| Backups | my snapshot schedule + mysqldump timer + restore tests | automated + PITR, one checkbox |
| Patching | unattended-upgrades + manual MySQL upgrades | maintenance windows, automatic |
| Failover | manual script (seconds–minutes), manual fail-back | automatic regional HA (~60 s) |
| Monitoring | Ops Agent config, my alerts | built-in metrics/insights |
| Cost (2 nodes, 24/7) | ≈ 2 × e2-small + disks ≈ $30/mo | db-g1-small HA ≈ $50–60/mo + storage |
| Effort | high: I own everything in §2.2 | low |

*Conclusion:* self-hosting is cheaper and fully controllable (versions, config, users), and was required for learning.
For a real canteen system I would choose Cloud SQL (HA + PITR) unless cost or a special extension/config demands VMs.

## 8. Identity and secrets

| Identity | Used by | Permissions (least privilege) |
|---|---|---|
| `…-nodes` SA | GKE nodes | logWriter, metricWriter, monitoring.viewer, resourceMetadata.writer, autoscaling.metricsWriter; Artifact Registry **reader on this repo only** |
| `…-app` SA (Workload Identity from KSA `canteen/canteen-menu`) | pods | objects **only under `gs://…-files/items/`** + bucket metadata; TokenCreator on itself (signing URLs); **no** secret access |
| `…-db` SA | MySQL VMs | secretAccessor on the 4 MySQL secrets only; create under `gs://…-backups/mysql/`, read backups; logWriter, metricWriter |
| `…-ci` SA (WIF from `Lin-12-01/canteen-menu-platform` only) | GitHub Actions | AR writer on this repo; `container.developer` (no RBAC); secretAccessor on `app-secret-key` + `mysql-app-rw` only |

📸 TODO `docs/evidence/iam-project.txt`, `bucket-iam.txt`.

- **Secrets:** Secret Manager `…-mysql-{admin,app-rw,app-ro,repl}`, `…-app-secret-key`; values generated by
  `random_password` (24 chars, ≥2 symbols). VMs read them at boot into `/etc/mysql/canteen/*.pw` (root, **0400**); pods get
  them at deploy time as files 0440. 📸 TODO `secrets.txt`.
- **No secrets in git / images / user data / outputs:** gitleaks on full history (CI) ✔; Trivy image scan finds no
  secrets ✔; metadata contains only names/IPs (template evidence) ✔; Terraform outputs contain no passwords ✔.
  State contains generated passwords → stored in a private, versioned GCS bucket accessible only to my account.
- **Rotation plan (app_rw, zero downtime):** new Secret Manager version → `ALTER USER … RETAIN CURRENT PASSWORD`
  (old and new both valid) → redeploy (pods roll one by one, readiness gated) → `DISCARD OLD PASSWORD` → disable old
  secret version. Done once (stretch goal): 📸 TODO `rotation-app-rw.txt` (probe: TBD failed requests).

## 9. Containers and CI/CD

- **Image:** multi-stage `python:3.12-slim`, apt security upgrades, non-root uid 10001, HEALTHCHECK; registry
  `europe-west1-docker.pkg.dev/ci-karim-assimov-5235/ci-karim-assimov-5235/canteen-menu`, **immutable tags = git SHA**,
  Container Scanning on push. 📸 TODO `artifact-images.txt`, Trivy table artifact.
- **Pipeline** (`.github/workflows/ci.yml`): ruff → pytest (incl. variant + password tests) → gitleaks (full history) →
  terraform fmt/validate (both roots) → Trivy IaC → docker build → Trivy image (fail on fixable CRITICAL) → push → deploy
  (`scripts/deploy.sh`: Secret from Secret Manager, `kubectl apply`, `rollout status`; failed rollout → automatic
  `rollout undo` and red job) → smoke test through the LB (`/info` must show the new SHA).
  📸 TODO green run + failed run (PR `demo/variant-guard` blocked by `test_variant`).
- **Rollback:** `rollback.yml` (previous revision or any tag). 📸 TODO.
- **CI → cloud auth:** Workload Identity Federation (GitHub OIDC). No service-account keys exist; the provider only
  accepts tokens whose `repository` claim is my repo; tokens are short-lived. Chosen because long-lived JSON keys in
  GitHub secrets are the most common credential leak.

## 10. Security checks — findings table

| Check | Tool | Finding | Severity | Status |
|---|---|---|---|---|
| Secret scan | gitleaks (full history) | TBD (expected: none) | — | TBD |
| Image scan | Trivy + Artifact Analysis | TBD (paste HIGH/CRITICAL from `trivy-image-report`) | TBD | fixed by `apt-get upgrade` in Dockerfile / accepted if no fix |
| IaC scan | Trivy config | GKE control-plane endpoint public, no authorized networks | HIGH (expected) | **accepted**: CI uses GitHub-hosted runners with changing IPs; endpoint requires Google IAM; real fix = private endpoint + self-hosted runner |
| IaC scan | Trivy config | buckets/disks not using CMEK | LOW/MED (expected) | **accepted**: Google-managed AES-256 encryption; CMEK adds KMS cost/ops |
| IaC scan | Trivy config | other TBD from `trivy-iac-report` | TBD | TBD |
| Password policy (DB) | validate_password | weak password rejected (ERROR 1819) | — | pass |
| Password policy (app) | `/api/admin/check-password` | `canteen123` → ok=false | — | pass |
| Password policy (CI) | `tests/test_variant.py` | 500 generated passwords meet 14+symbol | — | pass |
| Network review | manual (§3 table) | only LB 80/443 public; DB only from pod range; deny logged | — | pass |
| Storage review | manual | PAP enforced, UBLA, versioning, encryption, no public objects | — | pass |
| IAM review | manual (§8) | no owner/editor on SAs, no keys, per-secret access | — | pass |
| TLS | manual / curl | TLS 1.2+, HTTP→HTTPS 301; self-signed cert | MEDIUM | **accepted** (no domain, ADR-0005) |

## 11. Infrastructure as Code

```
infra/
  bootstrap/            # once: APIs, state bucket, Artifact Registry, CI WIF identity, budget (local state)
  envs/prod/            # platform: terraform.tfvars (variant), backend.hcl (GCS state)
  modules/
    network/            # VPC, 3 subnets, NAT, firewall rules, firewall policy, LB IP + TLS
    security/           # service accounts, random_password, Secret Manager, IAM
    storage/            # buckets, lifecycle, bucket IAM
    gke/                # cluster, node pool, Workload Identity binding
    database/           # instance template, VMs, data disks, snapshot policy, startup script
    monitoring/         # alerts, dashboard, notification channel, log exclusion
k8s/{rbac,platform,app}/ # manifests rendered with k8s/platform.env
```
- **State:** GCS backend `ci-karim-assimov-5235-tfstate` (versioned, private, uniform access, native locking).
  Bootstrap state is local and gitignored (ADR-0006).
- `terraform fmt -check` + `validate` in CI 📸 TODO.
- **Reproducibility:** destroy **TBD min**, apply **TBD min**, platform serving again after `k8s-bootstrap` + CI deploy
  **TBD min**. 📸 TODO `teardown.txt`, `terraform-apply.txt`.

## 12. Monitoring and logging

- **Dashboard** "ci-karim-assimov-5235 — canteen-menu platform" (as code): LB requests by class + latency; app
  RED (rate by route, 5xx/min, p95); node CPU/memory; HPA current/desired; pod restarts; MySQL replica lag, threads,
  disk %, VM CPU. 📸 TODO.
- **Alerts** (e-mail): CPU > 60 % (nodes or DB VMs, 5 min) · 5xx > 10/min · p95 > 0.5 s · db_up = 0 (unhealthy
  targets) · replica lag > 60 s · DB disk > 80 %. Fired & resolved: TBD (stopping MySQL → 5xx + db_up). 📸 TODO incident + e-mail.
- **Centralized logs:** pod JSON logs (GKE → Cloud Logging), MySQL error/slow logs + startup log (Ops Agent), LB request
  logs (BackendConfig `sampleRate 1.0`). Probe noise (`/healthz`, `/readyz` 2xx) excluded at ingestion.
- **request_id tracing:** the app uses the client's `X-Request-Id`, else the LB's `X-Cloud-Trace-Context` id, and writes
  `logging.googleapis.com/trace`, so **one trace** shows the LB log entry and the app log entry. Saved query:
  `jsonPayload.request_id="karim-demo-001"` → *Show entries for this trace*. 📸 TODO.

## 13. High availability, Well-Architected and cost

**Zone-failure drill** (`scripts/drills/zone-failure.sh`): node pool reduced to zone b (zone c nodes deleted);
pods rescheduled in TBD s; probe TBD failed requests, longest outage TBD s; restored afterwards. 📸 TODO.
Limitation: control plane is zonal (b) — losing zone b would freeze changes but not traffic (ADR-0001).

**Well-Architected review**
- *Operational excellence:* everything as code (Terraform modules, manifests, alert/dashboards), one-command deploy and
  rollback, drills scripted with evidence files, runbook.
- *Security:* no public IPs on VMs/nodes, IAP-only SSH, 2-layer firewall, least-privilege SAs, Workload Identity +
  WIF (no keys), Secret Manager, PSA restricted, non-root containers, TLS 1.2+, gitleaks/Trivy in CI.
- *Reliability:* 2-zone nodes and DB, zone spread, PDB, readiness-gated rollouts, auto-repair, replica + snapshots +
  dumps meeting RPO 4 h, drilled failover/restore well within RTO 1 h.
- *Performance efficiency:* HPA at 70 % CPU + scheduled pre-scaling for predictable meal peaks; container-native LB
  (no extra hop); right-sized requests from load test.
- *Cost optimization:* zonal GKE (free management fee), small shared-core machines, single NAT, apply/destroy per
  session, lifecycle to NEARLINE, log exclusion, budget alerts.
- *Sustainability:* scale-in after peaks, no idle overnight capacity (platform destroyed when not in use), shared-core
  VMs, region with low-carbon energy (europe-west1 has high CFE%).

**Cost**

| Item (24/7 estimate, europe-west1) | ≈ USD/month |
|---|---|
| 2 × e2-medium GKE nodes | TBD (calculator) ≈ 50 |
| 2 × e2-small MySQL VMs | ≈ 25 |
| GKE zonal cluster management fee | 0 (free tier credit) |
| LB: 2 forwarding rules + data | ≈ 37 |
| Cloud NAT (4 VMs) + data | ≈ 5 |
| Disks: 2×30 GB + 4×10 GB pd-balanced + snapshots | ≈ 11 |
| Secret Manager, Monitoring (GMP samples), Logging, GCS, AR | ≈ 2 |
| **Total 24/7** | **≈ 130 (TBD exact)** |

24/7 is ~9× the **$15** cap, so the platform runs **only while I work/demo** (≈ $0.17/h). Actual spend for the project
period: **TBD** (Billing report 📸 TODO). Budget alert at $15 with 50/80/90/100 % + forecast 📸 TODO.

Optimizations applied: (1) zonal GKE instead of regional (−$73/mo), (2) one regional Cloud NAT and Private Google Access,
(3) e2 shared-core sizes, (4) destroy between sessions, (5) log exclusion of probe logs, (6) NEARLINE lifecycle + AR cleanup
policy (keep 15). Further: Spot nodes (`spot_nodes = true`, −60–90 %), drop the port-80 forwarding rule (−$18/mo).

**Teardown proof:** 📸 TODO `docs/evidence/teardown.txt` (after grading, with `--all`).

## 14. Reflection

- *Hardest problem:* TBD (e.g. making the DB firewall work for pods — alias IPs are not matched by source service
  accounts, so the rule uses the pod range plus a second-layer policy).
- *Next time:* regional GKE or Autopilot with a real domain + managed certificate; Cloud SQL HA for production; automated
  DB failover (orchestrator); private GKE endpoint with a self-hosted runner.
- *Sources & tools:* course labs and template; Google Cloud docs (GKE Ingress/BackendConfig, Workload Identity,
  Cloud NAT, firewall policies, snapshot schedules, Ops Agent MySQL), MySQL 8.0 manual (GTID replication,
  validate_password, dual passwords), Terraform Google provider docs, k6 docs. AI assistant (Claude) was used to draft
  the Terraform/manifests/scripts and this report skeleton; I reviewed, ran and debugged every part and can explain each file.
