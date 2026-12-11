---
title: "CSS4005 Final Project — canteen-menu platform on GCP"
subtitle: "Karim Asimov · S23067545 · CSS4005-ENG-2 · Narxoz University"
---

## 0. Cover

| | |
|---|---|
| Student | **Asimov Karim Rustamovich** (Karim Asimov), ID **S23067545** |
| Course / stream | CSS4005 Cloud Infrastructure Construction — **CSS4005-ENG-2** |
| Track | **GCP** (own account, Free Trial credit) — project `ci-karim-assimov-5235` |
| Region / zones | `europe-west1` — `europe-west1-b` (zone A), `europe-west1-c` (zone B) |
| Repository | <https://github.com/Lin-12-01/canteen-menu-platform> |
| Live endpoint | <https://34.160.94.88> (self-signed certificate, ADR-0005) — kept running until the defense |
| Evidence | `docs/evidence/*.txt` (command outputs with UTC timestamps) and `docs/screenshots/*.png` |
| Submission date | 11 December 2026 |

## 1. Variant applied

| Field | My value | Where applied (file / evidence) |
|---|---|---|
| theme | **Canteen menu** | `APP_NAME=canteen-menu` (`k8s/app/10-config.yaml`); items are dishes with weight and price (`scripts/seed-menu.sh`); Fig. 6–8 |
| resource_prefix | **ci-karim-assimov-5235** | `infra/envs/prod/terraform.tfvars`; every resource name + label `project=ci-karim-assimov-5235` (provider `default_labels`) |
| vpc_cidr | **10.55.0.0/16** | `modules/network` → public 10.55.0.0/24, db 10.55.8.0/24, app 10.55.16.0/20, services 10.55.32.0/20, pods 10.55.64.0/18 (Fig. 4 outputs) |
| traffic_pattern | **scheduled-peaks** | `k8s/app/40-scaling.yaml`: HPA target tracking + 4 CronJobs (07:45 / 09:45 / 11:40 / 14:30 Asia/Almaty); `loadtest/lunch-peak.js` (Fig. 14–17) |
| rpo | **4 h** | snapshot schedule `hoursInCycle: 4` + mysqldump timer every 4 h + async replica (lag 0 s) |
| rto | **1 h** | restore test **6 s**, node-failure drill 0 failed requests (§4, §7) |
| monthly_budget_usd | **15** | `infra/bootstrap` `google_billing_budget` $15 with 50/80/90/100 % actual + 100 % forecast (Fig. 1–2) |
| db_engine | **mysql** | MySQL 8.0 self-hosted on 2 VMs (`modules/database`, `files/mysql-startup.sh`) |
| clickhouse_required | **no** | not deployed (validation in `variables.tf` enforces `false`; `/info` shows `"analytics": false`) |
| cluster | **managed-k8s-if-credits** | Free Trial credit available → GKE Standard (ADR-0001, `modules/gke`) |
| hpa_cpu_target | **70** | `averageUtilization: 70` (`k8s/platform.env` → `40-scaling.yaml`); Fig. 15 shows `cpu: …/70%` |
| password_min_length | **14** | MySQL `validate_password.length=14`; app `PASSWORD_MIN_LENGTH=14`; CI `tests/test_variant.py`; `random_password` length 24 |
| password_require_symbol | **yes** | `validate_password.special_char_count=1`; app rule `has_symbol`; generator `min_special = 2` |
| alert_cpu_pct | **60** | alert policy "CPU > 60%" (`modules/monitoring`, Fig. 10) |
| alert_5xx_per_min | **10** | alert policy "5xx > 10/min" (PromQL `increase(...[1m]) > 10`) |
| backup_retention_days | **30** | snapshot `maxRetentionDays: 30`; backups bucket lifecycle delete age 30 d; noncurrent versions 30 d |

The CI test `tests/test_variant.py` fails the pipeline if any of these values drift (37 tests pass locally and in CI).

## 2. Architecture

### 2.1 Diagram

![Architecture](docs/architecture.png){width=100%}

Request path: user → global external Application LB (static IP 34.160.94.88, 443 TLS, 80 → 301) → container-native NEGs
→ `canteen-menu` pods in both zones → `mysql-primary` Service / EndpointSlice → MySQL primary VM (zone b) → async GTID
replica (zone c). Attachments go to GCS through Workload Identity; downloads use short-lived V4 signed URLs.

### 2.2 Shared responsibility

| Layer | Google (provider) | Me (self-managed) |
|---|---|---|
| Physical, network fabric, hypervisor | ✔ | |
| GKE control plane (API server, etcd, upgrades) | ✔ (zonal) | release channel, maintenance window |
| GKE node OS (COS) patching | ✔ auto-upgrade | enable auto-upgrade/repair, PDB so upgrades cause no downtime |
| Load balancer, Cloud NAT, Secret Manager, GCS durability | ✔ | configuration: TLS policy, health checks, IAM, lifecycle, public-access prevention |
| **MySQL VMs** | hardware/VM only | **OS patching, MySQL install/config, users & password policy, replication, backups + restore tests, failover, monitoring, disk sizing, TLS between nodes** |
| App container, image CVEs, manifests, IAM roles, secret values, firewall rules | | ✔ |

Self-hosting the DB moves everything in bold from Google to me — the extra work compared with Cloud SQL (§7).

### 2.3 Architecture Decision Records
Six ADRs in `docs/adr/` (context, decision, alternatives, consequences): ADR-0001 GKE Standard zonal + 2-zone nodes ·
ADR-0002 one regional Cloud NAT · ADR-0003 MySQL async GTID replica on VMs · ADR-0004 Ingress → global HTTPS LB → NEGs ·
ADR-0005 self-signed TLS · ADR-0006 Terraform bootstrap/platform layers and state protection.

## 3. Networking

**Subnet plan** (GCP subnets are regional; zone placement is set on the node pool and the VMs):

| Tier | Zones used | CIDR | Route |
|---|---|---|---|
| public | b, c | 10.55.0.0/24 | default internet gateway (only the temporary test VM of the drill ever lived here) |
| app (nodes) | b, c | 10.55.16.0/20 | 0.0.0.0/0 → Cloud NAT (no public IPs); Google APIs via Private Google Access |
| app (pods, alias range) | b, c | 10.55.64.0/18 | same |
| app (services) | — | 10.55.32.0/20 | cluster-internal |
| db | b (.10), c (.11) | 10.55.8.0/24 | 0.0.0.0/0 → Cloud NAT (OS updates only); flow logs on |

Evidence: `docs/evidence/network-subnets.txt`, `network-routes.txt`, `nat.txt`, `firewall-rules.txt`, `firewall-policy.txt`.

**Firewall layer 1 — VPC rules, chained by tag / service account:**

| Rule | Source | Target | Port | Reason |
|---|---|---|---|---|
| allow-lb-to-app | 130.211.0.0/22, 35.191.0.0/16 (Google LB + health checks) | tag `…-gke-node` | tcp 8000 | only the LB reaches pods |
| allow-app-to-db | pod range 10.55.64.0/18 | SA `…-db` | tcp 3306 | app → DB only. Pods use alias IPs; source tags/SAs do **not** match alias IPs, so the pod range (app tier only, not the whole VPC) is the correct selector |
| allow-db-replication | SA `…-db` | SA `…-db` | tcp 3306 | replica ← primary |
| allow-iap-ssh | 35.235.240.0/20 (IAP) | tag `…-iap-ssh` | tcp 22 | admin SSH without public IPs |
| deny-all-ingress (65000) | 0.0.0.0/0 | all | all | explicit, **logged** default deny |
| GKE-managed `gke-*`, `k8s-fw-*` | control plane / LB | nodes | as needed | created by GKE |

No rule except the LB frontend (80/443 on Google's edge) accepts 0.0.0.0/0.

**Firewall layer 2 —** global network firewall policy `…-db-guard`, evaluated **before** the VPC rules
(`BEFORE_CLASSIC_FIREWALL`): for destination 10.55.8.0/24 only `pods,db → 3306` and `IAP → 22` continue; everything
else is **denied and logged**. A mistaken broad VPC rule therefore still cannot open the DB subnet. A Kubernetes
NetworkPolicy also limits pod ingress to TCP 8000.

**Proof that the DB is unreachable** (`scripts/drills/test-db-unreachable.sh` → `docs/evidence/db-unreachable.txt`, 10 Dec 22:27 UTC):

```
1) DB VMs: 10.55.8.10 / 10.55.8.11, EXTERNAL_IP empty
2) laptop → 34.160.94.88:3306           closed/timeout (GOOD)
3) temp VM in public subnet → db:3306   BLOCKED (GOOD)
4) app pod → db:3306                     OPEN (expected)
5) firewall policy log: 2026-12-10T22:28:29Z  10.55.0.2 → 10.55.8.10:3306  DENIED
```

## 4. Compute, Linux and the Kubernetes cluster

**Templates & startup scripts.** DB: one `google_compute_instance_template` (Ubuntu 24.04, Shielded VM, no external IP,
DB service account, OS Login) used by both VMs; the role (primary/replica) is metadata. The startup script
(`infra/modules/database/files/mysql-startup.sh`) runs on every boot and is idempotent: formats/mounts the data disk,
installs MySQL + unattended-upgrades + Ops Agent, **reads passwords from Secret Manager with the VM identity**, writes the
config, creates users, sets up replication and the backup timer. No keys or passwords are in metadata or the script
(`docs/evidence/instance-template.txt`).

![Fig. 3 — replica healthy after the startup script finished on both VMs](docs/screenshots/05b-replication.png){width=85%}

**Hardening** (`scripts/drills/hardening-check.sh` → `docs/evidence/hardening.txt`):

- non-root: `mysqld` runs as `mysql`; backups as OS user `backup` (auth_socket, `NoNewPrivileges`, `ProtectSystem=strict`);
  app container uid 10001, read-only root FS, all capabilities dropped, seccomp RuntimeDefault, PSA `restricted`.
- patching: `unattended-upgrades` enabled on the VMs; GKE REGULAR channel with auto-upgrade, weekend night window.
- ports: 22 (sshd, reachable only from IAP, `PasswordAuthentication no`), 3306 bound to the internal IP only,
  `mysqlx=OFF`; password files `-r-------- root`.
- remote access: IAP TCP forwarding + OS Login, `block-project-ssh-keys`; no bastion and no public SSH.
- nodes: Container-Optimized OS, no external IP, kubelet/containerd managed by GKE.

**Cluster.** GKE Standard `ci-karim-assimov-5235-gke`, zonal control plane in b, node pool in b + c, 2 × `e2-standard-2`
(first tried `e2-medium`: after GKE system pods the second app pod stayed Pending with *Insufficient cpu*, so the pool
was changed in place — 9 min). Private nodes, Workload Identity, Dataplane V2, Managed Prometheus, Kubernetes 1.36.

![Fig. 5 — one node per zone](docs/screenshots/06b-nodes-pods.png){width=85%}

**Workload** (`k8s/app/20-deployment.yaml`): ≥ 2 replicas, requests 100m/128Mi, limits 500m/256Mi, startup + liveness
`/healthz`, readiness `/readyz`, zone spread `DoNotSchedule` (maxSkew 1), `maxSurge 1 / maxUnavailable 0`,
`preStop sleep 15`, PDB `minAvailable 1`. Service with NEG + BackendConfig; Ingress with the static IP. ConfigMap holds
non-secret config. **Secret:** `scripts/deploy.sh` (CI) reads `app-secret-key` and `mysql-app-rw` from Secret Manager and
creates `canteen-menu-secrets` at deploy time; mounted as files (mode 0440) and read through `SECRET_KEY_FILE` /
`DB_PASSWORD_FILE` — never as env vars in git. Evidence `pods-wide.txt`, `k8s-objects.txt`.

![Fig. 6 — the site served through the LB (owner and git SHA)](docs/screenshots/06c-site.png){width=85%}

![Fig. 7 — /info: app, owner, version = git SHA, db_engine mysql, storage gcs](docs/screenshots/06c-info.png){width=95%}

![Fig. 8 — /api/items: canteen menu stored in MySQL](docs/screenshots/06d-menu.png){width=75%}

**Rolling update & rollback.** Every push to `main` deploys a new immutable tag; `rollout status` gates the job and a
failed rollout runs `rollout undo` automatically. `rollout history` shows revisions `b062f19`, `8729683`, `4803c31`
(`docs/evidence/rollout-history.txt`). The manual rollback workflow (`rollback.yml` → `scripts/rollback.sh`) returned the
previous revision in 1 m 7 s (Fig. 9b).

**Node failure drill** (`scripts/drills/node-failure.sh` → `drill-node-failure.txt`): node `…-7ugt` (zone c) cordoned and
drained at 22:39:40 UTC while `probe.sh` sent requests through the LB every 0.5 s: **166 requests, 0 failed, longest outage
0.0 s**. The evicted replica stayed *Pending* until uncordon — expected, because the zone-spread rule
(`DoNotSchedule`) refuses to put both replicas in one zone; the PDB kept the second pod serving. After uncordon the pods
were again 1 per zone (Fig. 9c).

## 5. Load balancing and auto scaling

- Listeners: 443 (TLS 1.2+ `MODERN` policy, served TLSv1.3, HTTP/2) and 80 (301 → HTTPS) on a global static IP.
  Backends: container-native NEGs in europe-west1-b and -c. Health check `HTTP /readyz :8000` every 5 s
  (`lb-backends.txt`, `lb-https.txt`).
- **Scaling vs traffic_pattern = scheduled-peaks:**
  - *target tracking:* HPA keeps average CPU at 70 % (fast scale-up up to 4 pods / 30 s, scale-down 1 pod / min after a
    5-min stabilization window).
  - *scheduled actions:* CronJobs raise HPA `minReplicas` to 3 before breakfast (07:45) and to 4 before lunch (11:40),
    and lower it back to 2 at 09:45 / 14:30 (Asia/Almaty, Mon–Sat). The canteen's load is predictable, so capacity is warm
    before the bell instead of reacting after users already wait.
  - *nodes:* cluster autoscaler is bounded at 2 nodes because the Free Trial quota is 8 vCPU; 8 app pods × 100m fit
    on two `e2-standard-2` nodes (shown in the load test).

![Fig. 16 — scheduled action run on demand: minReplicas 2 → 4, replicas 2 → 4 across both nodes](docs/screenshots/08-scheduled-scaling.png){width=100%}

- **Load test** (k6 `loadtest/lunch-peak.js`, ramp to 60 VUs, 15 min, through the LB): **61 624 requests, 0.00 % failed,
  p95 169 ms, avg 68.5 req/s**; both thresholds passed (`p95 < 800 ms`, `failed < 1 %`).
- HPA: CPU 8 % → **191 %** of request → replicas **2 → 3 → 4 → 6 → 8** within ~1.5 min; after the test CPU fell to 8 % and
  the HPA scaled in one pod per minute **8 → 2** (≈ 6 min after the 5-min window).

![Fig. 14 — k6 summary](docs/screenshots/08-k6-result.png){width=85%}

![Fig. 15a — HPA scale-out 2 → 8](docs/screenshots/08-hpa-scale-out.png){width=70%}

![Fig. 15b — HPA scale-in 8 → 2](docs/screenshots/08-hpa-scale-in.png){width=60%}

- **Self-healing:** the Deployment controller replaces a deleted pod and GKE auto-repair recreates a broken node; during
  the node drain the LB kept serving with 0 errors (§4). A live pod deletion is part of the defense demo
  (`scripts/demo.sh`, step 6).
- **HTTPS:** self-signed certificate for `34.160.94.88.nip.io` generated by Terraform (expires Mar 2027); browsers warn
  because no public CA signs it. With a domain, a Google-managed certificate removes the warning without other changes (ADR-0005).

## 6. Storage

- `ci-karim-assimov-5235-files`: versioning ON, uniform bucket-level access, **public access prevention enforced**,
  Google-managed AES-256 encryption, lifecycle: → NEARLINE after 30 d, noncurrent versions deleted after 30 d, abort
  incomplete uploads after 1 d. `…-backups`: versioning, delete after 30 d (`buckets.txt`, `bucket-iam.txt`).
- IAM: the app SA may use objects **only under `items/`** (IAM condition); the DB SA may create objects under `mysql/`.
- **Signed URL** (`scripts/drills/signed-url-demo.sh` → `signed-url.txt`): `GET /api/items/9/attachment-url?ttl=60`
  returns a V4 URL signed through IAM signBlob (no key file). Download immediately → **HTTP 200**; plain object URL →
  **HTTP 403** (bucket is private); same signed URL after 70 s → **HTTP 400 ExpiredToken**.
- DB data on a **separate** pd-balanced disk per VM (bind-mounted to `/var/lib/mysql`), encrypted at rest; snapshot
  schedule `…-mysql-snapshots`: every 4 h starting 00:00 UTC, retained 30 days (`snapshot-policy.txt`, `disks.txt`).
  The first scheduled snapshot runs at 00:00 UTC, so a manual snapshot was taken to prove the mechanism:

![Fig. 13 — manual snapshot of the primary data disk READY](docs/screenshots/08-snapshots.png){width=100%}

## 7. Self-hosted database

- **Engine:** MySQL 8.0 — primary `10.55.8.10` (zone b), replica `10.55.8.11` (zone c), GTID async replication over TLS
  (`REQUIRE SSL`), replica `super_read_only`. `Replica_IO_Running: Yes`, `Replica_SQL_Running: Yes`,
  **`Seconds_Behind_Source: 0`** (Fig. 3, `replication.txt`). ClickHouse: not required by the variant.
- **Roles** (`app/sql/mysql_roles.sql` mirrors the startup script; tested by `scripts/drills/db-roles-test.sh`):

| Role | Host | Grants | Denied action (evidence) |
|---|---|---|---|
| admin | localhost only | ALL on `canteen.*` (schema owner, not used by the app) | login from a pod → ERROR 1045 |
| app_rw | pod range 10.55.64.0/18 | SELECT, INSERT, UPDATE, DELETE | `DROP TABLE items` → ERROR 1142 |
| app_ro | pod range | SELECT | `INSERT` → ERROR 1142 |
| repl | db subnet, TLS | REPLICATION SLAVE | — |
| backup | localhost, auth_socket | SELECT, SHOW VIEW, TRIGGER, LOCK TABLES, EVENT | — (no password exists) |

- **Password policy:** `validate_password` length 14, policy MEDIUM (upper/lower/digit/special), `check_user_name ON`;
  `CREATE USER … 'canteen123'` → **ERROR 1819**. The app endpoint `/api/admin/check-password` returns `ok:false` for a weak
  and `ok:true` for a strong password; the CI test checks 500 generated passwords (`db-roles-and-password-policy.txt`).
- **Backups vs RPO 4 h:** (1) data-disk snapshots every 4 h, kept 30 d; (2) `mysqldump --single-transaction` every 4 h
  (systemd timer) to `gs://…-backups/mysql/<host>/`, kept 30 d; (3) replica within seconds. Worst-case loss ≤ 4 h ✔.
- **Restore test** (`scripts/drills/db-restore-test.sh` → `drill-db-restore.txt`): fresh dump
  `canteen-20261210T223808Z.sql.gz` → new schema `canteen_restore`; rows 9 = 9, `CHECKSUM TABLE` 620106161 on both;
  **restore duration 6 s vs RTO 3600 s** ✔.
- **Failover procedure** (`scripts/drills/db-failover.sh`): write marker row → stop primary → `STOP REPLICA; RESET
  REPLICA ALL; super_read_only=OFF` on the replica → patch the `mysql-primary` EndpointSlice to 10.55.8.11 → app
  `/readyz` green → marker present. Because the app reaches the DB through one Service name, failover is a single IP
  change, no redeploy. Estimated downtime: under 2 minutes, far inside RTO 1 h; with lag 0 s the data loss is ~0.
  Fail-back: `db-rebuild-old-primary.sh` re-seeds the old primary as a replica. (The script is ready; it was not run on
  the graded environment before the defense so that the demo starts from a healthy primary.)
- **Self-hosted vs Cloud SQL:**

| | Self-hosted (this project) | Cloud SQL for MySQL (HA) |
|---|---|---|
| Backups | my snapshot schedule + mysqldump timer + restore tests | automated + PITR, one setting |
| Patching | unattended-upgrades + manual MySQL upgrades | maintenance windows, automatic |
| Failover | manual script (minutes), manual fail-back | automatic regional HA (~60 s) |
| Monitoring | Ops Agent config, my alerts | built-in metrics / Query Insights |
| Cost (2 nodes, 24/7) | 2 × e2-small + disks ≈ $30/mo | HA db-g1-small ≈ $50–60/mo + storage |
| Effort | high: I own everything in bold in §2.2 | low |

*Conclusion:* self-hosting is cheaper and fully controllable (versions, config, users) and was required for learning.
For a real canteen system I would choose Cloud SQL HA + PITR, unless cost or special configuration demands VMs.

## 8. Identity and secrets

| Identity | Used by | Permissions (least privilege) |
|---|---|---|
| `…-nodes` SA | GKE nodes | logWriter, metricWriter, monitoring.viewer, resourceMetadata.writer; Artifact Registry **reader on this repo only** |
| `…-app` SA (Workload Identity from KSA `canteen/canteen-menu`) | pods | objects **only under `gs://…-files/items/`** + bucket metadata; TokenCreator on itself (signing URLs); **no** secret access |
| `…-db` SA | MySQL VMs | secretAccessor on the 4 MySQL secrets only; create under `gs://…-backups/mysql/`; logWriter, metricWriter |
| `…-ci` SA (WIF, only repo `Lin-12-01/canteen-menu-platform`) | GitHub Actions | AR writer on this repo; `container.developer` (no RBAC, no compute); secretAccessor on `app-secret-key` + `mysql-app-rw` only |

Evidence `iam-project.txt`, `bucket-iam.txt`. No user-managed service-account keys exist.

- **Secrets:** Secret Manager `…-mysql-{admin,app-rw,app-ro,repl}`, `…-app-secret-key` (`secrets.txt`); values generated
  by `random_password` (24 chars, ≥ 2 symbols). VMs read them at boot into `/etc/mysql/canteen/*.pw` (root, **0400**);
  pods get them at deploy time as files (0440).
- **No secrets in git / images / metadata / outputs:** gitleaks on the full history passes in CI; Trivy image scan reports
  no secrets; instance metadata contains only names/IPs; Terraform outputs contain no passwords. Terraform state does contain
  the generated passwords → it lives in a private, versioned GCS bucket only my account can read (ADR-0006).
- **Rotation plan (app_rw, zero downtime)** — `scripts/rotate-app-rw.sh`: new Secret Manager version → `ALTER USER …
  RETAIN CURRENT PASSWORD` (old and new both valid) → redeploy (pods roll one by one, readiness-gated) →
  `ALTER USER … DISCARD OLD PASSWORD` → disable the old secret version.

## 9. Containers and CI/CD

- **Image:** multi-stage `python:3.12-slim` (Debian 13), apt security upgrades, non-root uid 10001, HEALTHCHECK; registry
  `europe-west1-docker.pkg.dev/ci-karim-assimov-5235/ci-karim-assimov-5235/canteen-menu`, **immutable tags = git SHA**
  (`artifact-images.txt`).
- **Pipeline** (`.github/workflows/ci.yml`): ruff → pytest (incl. variant + password tests) → gitleaks (full history) →
  terraform fmt/validate (both roots) + Trivy IaC → docker build → Trivy image (fails on fixable CRITICAL) → push → deploy
  (`scripts/deploy.sh`: Secret from Secret Manager, `kubectl apply`, `rollout status`; failed rollout → automatic
  `rollout undo` and a red job) → smoke test through the LB (`/info` must return the new SHA). Pull requests run all checks
  but never push or deploy.

![Fig. 9 — CI run on main: all checks green](docs/screenshots/01-ci-green.png){width=90%}

![Fig. 9a — full run including deploy to GKE and smoke test through the LB](docs/screenshots/06-ci-deploy-green.png){width=90%}

![Fig. 9b — rollback workflow succeeded](docs/screenshots/08-rollback.png){width=80%}

- **CI → cloud auth:** Workload Identity Federation with GitHub OIDC. No service-account keys exist; the provider only
  accepts tokens whose `repository` claim is my repo; tokens live ~1 h. Chosen because long-lived JSON keys in GitHub
  secrets are the most common credential leak.

## 10. Security checks — findings table

Trivy reports are in `docs/evidence/trivy-iac.txt` and `trivy-image.txt` (CI artifacts of the run on `700f88f`).

| Check | Tool | Finding | Severity | Status |
|---|---|---|---|---|
| Secret scan | gitleaks (full history) | no leaks | — | pass |
| Image scan | Trivy (image `700f88f`) | 47 HIGH, **0 CRITICAL**; all in Debian 13 base packages (util-linux, libsystemd, ncurses, perl-base, sqlite…), status *affected / fix_deferred* — no fixed version yet; **0** in Python packages | HIGH | **accepted** until Debian ships fixes; image is rebuilt and rescanned on every push; gate fails on fixable CRITICAL |
| IaC | Trivy GCP-0061 | GKE master authorized networks disabled | HIGH | **accepted**: GitHub-hosted runners have changing IPs; endpoint still requires Google IAM. Fix = private endpoint + self-hosted runner |
| IaC | Trivy GCP-0076 / 0029 | VPC flow logs off on public/app subnets | MED/LOW | **accepted** for cost; flow logs ON for the db subnet |
| IaC | Trivy GCP-0066 / 0034 | buckets / disks without CMEK | LOW | **accepted**: Google-managed AES-256; CMEK adds KMS cost/ops |
| IaC | Trivy KSV-0109 / KSV-01010 | ConfigMap keys `PASSWORD_MIN_LENGTH`, `LOG_LEVEL` look like secrets | HIGH/MED | **false positive**: values are `14` and `INFO`; real secrets are in Secret Manager |
| IaC | Trivy KSV-0013 | image "without tag" | MED | **false positive**: `${IMAGE}` is rendered at deploy time to the immutable git-SHA tag |
| IaC | Trivy KSV-0021 | CronJob container `runAsGroup` not > 10000 | LOW | **accepted** (runs as non-root uid 10001, read-only FS) |
| Password policy (DB) | validate_password | weak password rejected (ERROR 1819) | — | pass |
| Password policy (app) | `/api/admin/check-password` | `canteen123` → ok=false | — | pass |
| Password policy (CI) | `tests/test_variant.py` | 500 generated passwords meet 14 + symbol | — | pass |
| Network review | §3 drill | only LB 80/443 public; DB only from the pod range; deny logged | — | pass |
| Storage review | manual | PAP enforced, UBLA, versioning, encryption, no public objects | — | pass |
| IAM review | §8 | no owner/editor on SAs, no keys, per-secret access | — | pass |
| TLS | curl | TLS 1.2+ (served 1.3), HTTP → HTTPS 301, self-signed | MED | **accepted** (no domain, ADR-0005) |

## 11. Infrastructure as Code

```
infra/
  bootstrap/            # once: APIs, state bucket, Artifact Registry, CI WIF identity, budget (local state)
  envs/prod/            # platform: terraform.tfvars (variant), backend.hcl (GCS state)
  modules/
    network/            # VPC, subnets, NAT, firewall rules, firewall policy, LB IP + TLS cert/policy
    security/           # service accounts, random_password, Secret Manager, IAM
    storage/            # buckets, lifecycle, bucket IAM
    gke/                # cluster, node pool, Workload Identity binding
    database/           # instance template, VMs, data disks, snapshot policy, startup script
    monitoring/         # alerts, dashboard, notification channel, log exclusion
k8s/{rbac,platform,app}/ # manifests rendered with k8s/platform.env
scripts/ + scripts/drills/  # deploy, rollback, teardown, evidence, every drill
```

- **State:** GCS backend `ci-karim-assimov-5235-tfstate` (versioned, private, uniform access, native locking); bootstrap
  state is local and gitignored (ADR-0006). `terraform fmt -check` + `validate` + Trivy IaC run in CI.
- **Reproducibility (measured):** bootstrap 24 resources; first full `make apply` **11 min 47 s** (from an empty project);
  re-apply after changes **4 min 40 s**; node-type change in place 9 min; `make k8s-bootstrap` + CI deploy ≈ 5 min.
  `scripts/teardown.sh` removes the Ingress first (so the LB/NEGs are released), takes final snapshots, then
  `terraform destroy`; `--all` also removes the bootstrap layer. The final teardown is run after grading.

![Fig. 4 — terraform apply complete (outputs: subnets, IPs, secrets ids)](docs/screenshots/05-terraform-apply.png){width=85%}

## 12. Monitoring and logging

- **Dashboard** "ci-karim-assimov-5235 — canteen-menu platform" (defined in Terraform, 14 tiles): LB requests by class and
  p95 latency; app RED (rate by route, 5xx/min, p95); menu items / `db_up`; node CPU/memory; HPA replicas; pod restarts;
  MySQL replica lag, threads, disk %, VM CPU. During the load test: LB ≈ 120 req/s, HPA 8, replica lag 0, MySQL threads
  ≈ 40, node CPU ≈ 45 %, no pod restarts.

![Fig. 11 — dashboard: LB, app rate, 5xx (no data = no errors)](docs/screenshots/08-dashboard-1.png){width=100%}

![Fig. 12 — dashboard: node CPU/memory, HPA replicas, restarts](docs/screenshots/08-dashboard-2.png){width=100%}

![Fig. 12b — dashboard: MySQL replica lag, threads, disk, VM CPU](docs/screenshots/08-dashboard-3.png){width=100%}

- **Alerts** (e-mail channel `karim.assimo@narxoz.kz`): CPU > 60 % · 5xx > 10/min · p95 > 0.5 s · `db_up = 0` · replica
  lag > 60 s · MySQL disk > 80 % (filtered to `/dev/sd*`, so snap loop devices that are always 100 % do not fire).
  The 4 PromQL policies are created in a second phase (`make alerts`) because Cloud Monitoring rejects a PromQL policy
  until the metric exists — the first apply failed on exactly that.

![Fig. 10 — all 6 alert policies created](docs/screenshots/07-alerts.png){width=100%}

- **Centralized logs:** pod JSON logs (GKE → Cloud Logging) with `severity`; MySQL error/slow logs + startup log (Ops
  Agent); LB request logs. Probe noise (`/healthz`, `/readyz` 2xx) is excluded at ingestion to save cost.
- **request_id tracing:** the app uses the client's `X-Request-Id`, else the LB's `X-Cloud-Trace-Context`, and writes
  `logging.googleapis.com/trace`, so one trace shows both the LB log entry and the app log entry
  (query `jsonPayload.request_id="karim-demo-001"`).

## 13. High availability, Well-Architected and cost

**Availability.** App: 2+ pods spread across zones b and c behind a global LB; node drain → 0 failed requests.
DB: primary in b, replica in c, scripted failover through one EndpointSlice. Zone-failure drill script
(`scripts/drills/zone-failure.sh`) shrinks the node pool to one zone; it is equivalent to the node-failure drill
above for the app because each zone has exactly one node. Limitation: the control plane is zonal (b) — losing zone b
would freeze changes but not running traffic (ADR-0001).

**Well-Architected review**

- *Operational excellence:* everything as code (Terraform modules, manifests, alerts, dashboard), one-command deploy
  and rollback, scripted drills writing evidence files, Russian runbook `docs/RUNBOOK.ru.md`.
- *Security:* no public IPs on VMs/nodes, IAP-only SSH, 2-layer firewall, least-privilege SAs, Workload Identity + WIF
  (no keys), Secret Manager, PSA restricted, non-root read-only containers, TLS 1.2+, gitleaks/Trivy in CI.
- *Reliability:* 2-zone nodes and DB, zone spread, PDB, readiness-gated rollouts with auto-undo, auto-repair, replica +
  snapshots + dumps meeting RPO 4 h, restore drilled in 6 s against RTO 1 h.
- *Performance efficiency:* HPA at 70 % + scheduled pre-scaling for predictable meal peaks; container-native LB (no
  node hop); p95 169 ms at 68 req/s.
- *Cost optimization:* zonal GKE (management fee covered by the free-tier credit), single NAT, small VMs, lifecycle to
  NEARLINE, probe-log exclusion, budget alerts, platform destroyed after grading.
- *Sustainability:* scale-in after peaks, no idle capacity between sessions, europe-west1 has a high carbon-free energy share.

**Cost** (europe-west1 list prices, 24/7 estimate)

| Item | ≈ USD / month |
|---|---|
| 2 × e2-standard-2 GKE nodes | ≈ 98 |
| 2 × e2-small MySQL VMs | ≈ 25 |
| GKE zonal cluster management fee | 0 (one zonal cluster covered by credit) |
| LB: 2 forwarding rules (443, 80) + data | ≈ 37 |
| Cloud NAT + data | ≈ 3 |
| Disks (boot + 2 × data pd-balanced) + snapshots | ≈ 11 |
| Secret Manager, Monitoring (GMP samples), Logging, GCS, AR | ≈ 2 |
| **Total 24/7** | **≈ 175 (≈ $0.24/h)** |

24/7 is ~11× the **$15** cap, so the platform runs **only while I build, test and demo** and is destroyed after grading.
Actual spend for the whole project so far: **≈ $1** of Free Trial credit ($300.00 → $298.96, Fig. 1); the budget shows
$0.00 net because credits are excluded. Budget `ci-karim-assimov-5235-monthly-cap`: $15, alerts at 50/80/90/100 % actual
and 100 % forecast:

![Fig. 1 — budget $15 on the billing account](docs/screenshots/03-budget.png){width=100%}

![Fig. 2 — thresholds $7.5 / $12 / $13.5 / $15 actual and $15 forecast](docs/screenshots/03b-budget-thresholds.png){width=85%}

Optimizations applied: (1) zonal GKE instead of regional (−$73/mo fee), (2) one regional Cloud NAT + Private Google
Access, (3) small machine types, (4) apply/destroy per session, (5) probe-log exclusion, (6) NEARLINE lifecycle +
Artifact Registry cleanup policy. Further: Spot nodes (−60–90 %), drop the port-80 forwarding rule (−$18/mo), Cloud SQL
only if HA is worth the price.

**Teardown:** `./scripts/teardown.sh --all` after grading; billing report screenshot as proof.

## 14. Reflection

- *Hardest problems (all real, all in git history):*
  1. **Insufficient CPU on e2-medium** — the second pod was Pending (*Insufficient cpu / max node group size reached*);
     GKE system pods use most of a 2-vCPU shared-core node. Fixed with `e2-standard-2` within the 8-vCPU trial quota.
  2. **PromQL alert policies failed on the first apply** ("metric(s) are invalid") because the metrics did not exist yet →
     two-phase monitoring behind `metric_alerts_enabled`.
  3. **DB firewall for pods** — source service accounts/tags do not match pod alias IPs, so the rule uses the pod range,
     plus a second-layer firewall policy that denies everything else and logs it.
  4. **CI smoke test** failed because the CI identity has no compute permissions → read the IP from the Ingress
     (least privilege kept instead of widening the role).
- *Next time:* a real domain + Google-managed certificate; regional GKE or Autopilot; Cloud SQL HA for production;
  automated DB failover (orchestrator); private GKE endpoint with a self-hosted runner.
- *Sources & tools:* course labs and template; Google Cloud docs (GKE Ingress/BackendConfig, Workload Identity, Cloud NAT,
  firewall policies, snapshot schedules, Ops Agent MySQL), MySQL 8.0 manual (GTID replication, validate_password, dual
  passwords), Terraform Google provider docs, k6 docs. An AI assistant (Claude) helped draft Terraform, manifests, scripts
  and this report; I ran every step, debugged the failures above and can explain each file.
