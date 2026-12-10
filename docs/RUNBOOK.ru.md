# Пошаговый гайд: от нуля до сдачи (CSS4005 Final Project, вариант Canteen menu)

> Всё делается в **WSL2 Ubuntu** (терминал) + браузер. Команды запускай **из корня репозитория**,
> если не сказано иное. Термины оставлены на английском — так же они будут на защите.

**Что получится:** GKE-кластер в 2 зонах за HTTPS Load Balancer, MySQL primary+replica на VM,
бакеты, Secret Manager, CI/CD в GitHub Actions, мониторинг с алертами — всё из Terraform.

**Сколько стоит:** работающая платформа ≈ **$0.17/час** (~$4/сутки). Поэтому правило:
**поработал → `./scripts/teardown.sh`**. Поднять заново — ~20 минут. За весь проект при такой
дисциплине выйдет ~$5–10 из $300 кредитов.

---

## Шаг 0. Поставить инструменты в WSL (один раз, ~10 мин)

```bash
sudo apt-get update && sudo apt-get install -y apt-transport-https ca-certificates gnupg curl unzip gettext-base python3-venv git

# Google Cloud CLI + kubectl + GKE auth plugin
curl -fsSL https://packages.cloud.google.com/apt/doc/apt-key.gpg | sudo gpg --dearmor -o /usr/share/keyrings/cloud.google.gpg
echo "deb [signed-by=/usr/share/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main" | sudo tee /etc/apt/sources.list.d/google-cloud-sdk.list
sudo apt-get update && sudo apt-get install -y google-cloud-cli google-cloud-cli-gke-gcloud-auth-plugin kubectl

# Terraform
curl -fsSL https://apt.releases.hashicorp.com/gpg | sudo gpg --dearmor -o /usr/share/keyrings/hashicorp.gpg
echo "deb [signed-by=/usr/share/keyrings/hashicorp.gpg] https://apt.releases.hashicorp.com $(lsb_release -cs) main" | sudo tee /etc/apt/sources.list.d/hashicorp.list
sudo apt-get update && sudo apt-get install -y terraform

# GitHub CLI (необязательно, но удобно)
sudo apt-get install -y gh

# проверка
gcloud version && terraform version && kubectl version --client && envsubst --version | head -1
```

Docker Desktop у тебя уже есть — проверь, что в Settings → Resources → WSL integration включён твой Ubuntu
(`docker ps` в WSL должен работать). Он нужен для локального запуска и для k6 (load test).

---

## Шаг 1. Аккаунт Google Cloud (браузер, ~10 мин)

1. Открой <https://console.cloud.google.com> → войди Google-аккаунтом → **Start free** (нужна карта, списаний не будет; дают **$300 на 90 дней**).
2. **Важно:** на trial действует лимит **8 vCPU одновременно**. У нас 2 ноды GKE (4 vCPU) + 2 VM MySQL (4 vCPU) = ровно 8,
   а autoscaler при нагрузке добавит третью ноду → упрёмся в лимит. Поэтому нажми **Billing → Upgrade / Activate full account**.
   Оставшиеся кредиты **сохраняются**, просто снимаются trial-лимиты. Защита от денег — budget alert (сделаем в шаге 4) и teardown.
   *(Если не хочешь апгрейдить: в `infra/envs/prod/terraform.tfvars` поставь `max_nodes = 2` — но тогда node scaling будет показать сложнее.)*
3. Запиши **Billing account ID**: Billing → Account management (формат `XXXXXX-XXXXXX-XXXXXX`).
4. Проверь валюту billing account (обычно USD). Если не USD — потом впиши её в `budget_currency`.

---

## Шаг 2. Проект GCP и логин (терминал, ~5 мин)

```bash
gcloud auth login                      # откроется браузер
gcloud auth application-default login  # credentials для Terraform (ADC), тоже браузер

gcloud projects create ci-karim-assimov-5235 --name="CSS4005 canteen menu"
gcloud billing projects link ci-karim-assimov-5235 --billing-account=XXXXXX-XXXXXX-XXXXXX
gcloud config set project ci-karim-assimov-5235
gcloud auth application-default set-quota-project ci-karim-assimov-5235
```

> Если `projects create` скажет, что ID занят — возьми, например, `ci-karim-assimov-5235-k` и замени project ID в:
> `infra/bootstrap/terraform.tfvars`, `infra/envs/prod/terraform.tfvars` (`project_id`),
> `k8s/platform.env` (`PROJECT_ID`, `APP_GSA`, `AR_REPO`). Префикс ресурсов (`resource_prefix`) **не меняй** — он из варианта.
> `pytest` проверит, что всё согласовано.

---

## Шаг 3. Репозиторий на GitHub (~5 мин)

1. Открой <https://github.com/weeebdev-edu/css4005-final-project> → **Use this template → Create a new repository**.
   Owner: `Lin-12-01`, name: **`canteen-menu-platform`**, **Public**.
   (Другое имя → поменяй `github_repository` в `infra/bootstrap/terraform.tfvars`.)
2. В WSL:
   ```bash
   cd ~ && git clone https://github.com/Lin-12-01/canteen-menu-platform.git && cd canteen-menu-platform
   unzip -o ~/Downloads/canteen-menu-platform.zip -d /tmp/cmp && cp -r /tmp/cmp/canteen-menu-platform/. .
   # путь к zip из Windows: /mnt/c/Users/<твой_пользователь>/Downloads/canteen-menu-platform.zip
   ```
3. Впиши свои значения (это не секреты):
   - `infra/bootstrap/terraform.tfvars`: `billing_account_id`, `alert_email`
   - `infra/envs/prod/terraform.tfvars`: `alert_email`
4. Локальная проверка и первый commit:
   ```bash
   make fmt-tf                       # terraform fmt (CI проверяет форматирование!)
   make validate-tf                  # terraform validate обоих корней (скачает providers)
   make venv && make test && make lint
   git add -A && git commit -m "Canteen menu platform: terraform, k8s, ci/cd, docs" && git push
   ```
   В GitHub → **Actions** должен пройти `ci` (lint, tests, gitleaks, terraform validate, trivy, build).
   Push образа и deploy пока пропускаются — это нормально (ещё нет переменных GCP).

---

## Шаг 4. Bootstrap: state bucket, registry, CI identity, budget (~3 мин)

```bash
make bootstrap-tf        # = terraform init + apply в infra/bootstrap, ответь "yes"
```
Создаст: API, бакет `ci-karim-assimov-5235-tfstate`, Artifact Registry, service account для CI +
Workload Identity Federation для GitHub, **budget $15** с письмами на 50/80/90/100 %.

Если ошибка про budget/quota project — проверь, что сделал `set-quota-project` из шага 2.
Если ошибка про валюту — поставь `budget_currency` как у billing account.

Потом передай GitHub переменные (идентификаторы, не секреты):
```bash
gh auth login            # один раз
./scripts/set-github-vars.sh false
```
Без `gh`: GitHub → Settings → Secrets and variables → Actions → **Variables** → добавь
`GCP_WIF_PROVIDER`, `GCP_CI_SA` (значения из `terraform -chdir=infra/bootstrap output`) и `DEPLOY_ENABLED=false`.

📸 Скрин: Billing → Budgets & alerts (бюджет $15 и пороги) — для отчёта §13.

---

## Шаг 5. Поднять платформу (~20 мин, дальше это платно ~$0.17/ч)

```bash
make apply               # terraform init (GCS backend) + apply, время пишется в docs/evidence/terraform-apply.txt
terraform -chdir=infra/envs/prod output
```
Самое долгое — GKE (10–15 мин). MySQL VM настраиваются сами при загрузке ещё ~5 мин после apply.
Проверить, что MySQL поднялся и реплика работает:
```bash
./scripts/ssh-db.sh primary 'sudo journalctl -t mysql-startup -n 5 --no-pager'
./scripts/ssh-db.sh replica 'sudo mysql -e "SHOW REPLICA STATUS\G" | grep -E "Running|Behind"'
```
Ожидаем `Replica_IO_Running: Yes`, `Replica_SQL_Running: Yes`.
(Первый `gcloud compute ssh` создаст SSH-ключ — просто жми Enter.)

## Шаг 6. Kubernetes: namespace, RBAC, endpoint базы (1 мин)

```bash
./scripts/k8s-bootstrap.sh
```

## Шаг 7. Первый deploy через CI

```bash
gh variable set DEPLOY_ENABLED --body true      # или в UI
gh workflow run ci --ref main                    # или Actions → ci → Run workflow
gh run watch
```
CI соберёт образ, просканирует, запушит `:<git-sha>`, создаст Secret из Secret Manager, применит манифесты
и дождётся readiness. Первый раз LB поднимается ещё 3–7 минут после deploy (smoke-test подождёт).

Проверка:
```bash
IP=$(terraform -chdir=infra/envs/prod output -raw lb_ip); echo https://$IP
curl -k https://$IP/info
./scripts/seed-menu.sh        # меню столовой: плов, лагман, манты...
```
Открой `https://<IP>` в браузере → «Not secure / Advanced → Proceed» (self-signed, так и задумано — ADR-0005).
Должно быть: `canteen-menu`, `Owner: Karim Asimov (S23067545)`, версия = git sha.

---

## Шаг 8. Доказательства для отчёта (≈2–3 часа, можно за 1–2 сессии)

Все скрипты пишут вывод в `docs/evidence/*.txt` — их потом вставляешь в отчёт (или скрины терминала).

| # | Команда | Для раздела отчёта |
|---|---|---|
| 1 | `./scripts/collect-evidence.sh` | почти все разделы: nodes по зонам, pods -o wide, HPA, subnets, firewall, buckets, disks, secrets, IAM, registry… |
| 2 | `./scripts/drills/test-db-unreachable.sh` | §3 DB недоступна из интернета и public tier |
| 3 | `./scripts/drills/hardening-check.sh` | §4 non-root, `ss -tulpn`, patching |
| 4 | `./scripts/drills/db-roles-test.sh` | §7 роли + denied actions + слабый пароль отклонён |
| 5 | `./scripts/drills/signed-url-demo.sh` | §6 signed URL работает, через 70 с — expired |
| 6 | `./scripts/drills/db-restore-test.sh` | §7 restore + время vs RTO |
| 7 | `./scripts/drills/node-failure.sh` | §4 node drill |
| 8 | `./scripts/drills/self-healing.sh` | §5 kill pod + delete node VM |
| 9 | `./scripts/drills/zone-failure.sh` | §13 zone drill (~10 мин) |
| 10 | `./scripts/drills/db-failover.sh` | §7 failover, RTO/RPO (делай **последним** в сессии — после него проще teardown+apply) |
| 11 | `./scripts/rotate-app-rw.sh` | §8 rotation (stretch goal) |

### Алерты на метрики приложения и БД (второй этап apply)
Cloud Monitoring не даёт создать PromQL-алерт на метрику, которой ещё нет. Поэтому 4 алерта
(5xx, p95, db_up, replica lag) создаются после деплоя, когда метрики уже пошли (~10 мин):
```bash
make alerts
```

### Load test (scheduled peak) + scaling
В одном терминале:
```bash
kubectl -n canteen get hpa -w
```
во втором `kubectl get nodes -L topology.kubernetes.io/zone -w`, в третьем:
```bash
docker run --rm -i -e BASE_URL=https://$IP grafana/k6 run - <loadtest/lunch-peak.js | tee docs/evidence/loadtest-k6.txt
```
📸 Скрины: Monitoring → Dashboards → **ci-karim-assimov-5235 — canteen-menu platform** (RPS, p95, HPA replicas, node CPU)
во время и после теста. Должно быть видно scale-out (pods 2→8, ноды 2→3) и scale-in.

Scheduled action (не ждать 11:40): 
```bash
kubectl -n canteen create job --from=cronjob/peak-lunch-up manual-lunch-up
kubectl -n canteen logs job/manual-lunch-up && kubectl -n canteen get hpa
kubectl -n canteen create job --from=cronjob/peak-lunch-down manual-lunch-down
```

### Rolling update + rollback
- Любой commit в main → CI задеплоит новый sha (rolling update). Параллельно `./scripts/drills/probe.sh 240` → 0 ошибок.
- Rollback: GitHub → Actions → **rollback** → Run workflow (пусто = предыдущая версия) или `./scripts/rollback.sh`.
- «Плохой» deploy с авто-откатом: `./scripts/deploy.sh does-not-exist` → ImagePullBackOff → через 5 мин скрипт сам сделает `rollout undo`.
- `kubectl -n canteen rollout history deploy/canteen-menu` 📸

### Красный CI (failed run, заблокированный проверкой)
```bash
git checkout -b demo/variant-guard
sed -i 's/^hpa_cpu_target          = 70/hpa_cpu_target          = 50/' infra/envs/prod/terraform.tfvars
git commit -am "demo: wrong HPA target" && git push -u origin demo/variant-guard
gh pr create --fill
```
PR упадёт на `pytest` (test_variant) → 📸 скрин. PR **не мержи**, закрой.

### Алерт firing → resolved
```bash
./scripts/ssh-db.sh primary 'sudo systemctl stop mysql'
for i in $(seq 1 300); do curl -sk -o /dev/null https://$IP/api/items; sleep 0.3; done   # 5xx > 10/мин
# подожди письма (2–5 мин): "5xx > 10/min" и "db_up = 0"
./scripts/ssh-db.sh primary 'sudo systemctl start mysql'
```
📸 Monitoring → Alerting → инцидент (Open → Closed) + письма в почте.

### Логи по request_id
```bash
curl -sk -H 'x-request-id: karim-demo-001' https://$IP/api/items >/dev/null
```
Logs Explorer → запрос:
```
resource.type="k8s_container" resource.labels.namespace_name="canteen" jsonPayload.request_id="karim-demo-001"
```
Открой запись → поле `trace` → «Show entries for this trace» — увидишь **и запись LB** (`resource.type="http_load_balancer"`),
и запись приложения. Нажми **Save** (saved query) 📸.

### Снапшоты и бэкапы
Snapshot schedule делает снимки каждые 4 ч (00/04/08/12/16/20 UTC = 05/09/13/17/21/01 по Алматы),
mysqldump — в :15 тех же часов. Если сессия короче — для демонстрации сделай вручную:
```bash
./scripts/ssh-db.sh primary 'sudo systemctl start mysql-backup.service'
gcloud compute disks snapshot ci-karim-assimov-5235-mysql-primary-data --zone europe-west1-b --snapshot-names manual-demo-1 --labels role=mysql-snapshot
```

### Стоимость
- <https://cloud.google.com/products/calculator> → добавь: 2× e2-medium + 2× e2-small (24/7, europe-west1), 2× forwarding rules,
  Cloud NAT, диски (2×30 GB + 4×10 GB pd-balanced), GKE (zonal — management fee $0). Сохрани ссылку/скрин 📸.
- Billing → Reports (фильтр по проекту) — фактические траты 📸.

---

## Шаг 9. Destroy → apply (reproducibility, с таймингом)

```bash
time ./scripts/teardown.sh          # destroy + удаление снапшотов + проверка «ничего не осталось»
make apply                           # снова ~20 мин, время в docs/evidence/terraform-apply.txt
./scripts/k8s-bootstrap.sh && gh workflow run ci --ref main
```
📸 оба времени — в отчёт §11.

**После каждой рабочей сессии:** `./scripts/teardown.sh` (bootstrap остаётся, он почти бесплатный).

---

## Шаг 10. Видео-демо (если на защите платформа будет выключена)

До teardown запиши ≤10 мин (OBS / Xbox Game Bar `Win+Alt+R`): сайт через LB → `kubectl get pods -o wide` →
`kubectl get hpa` → один drill (node drain или DB failover) → дашборд. Ссылку — в обложку отчёта.

## Шаг 11. Отчёт → PDF и сдача

1. Открой `REPORT.md`, замени все `📸 TODO` на скрины/вывод из `docs/evidence/`, цифры `TBD` — на свои.
2. PDF: в VS Code расширение **Markdown PDF** (yzane) → правый клик → *Export (pdf)*;
   или `pandoc REPORT.md -o REPORT.pdf --resource-path=.` (если стоит LaTeX).
3. Положи `REPORT.pdf` в корень репо, `git push`.
4. Сдай: ссылку `https://github.com/Lin-12-01/canteen-menu-platform` + `REPORT.pdf`.

## Шаг 12. После оценки — полная зачистка

```bash
./scripts/teardown.sh --all          # platform + registry + state bucket + WIF + budget
gcloud projects delete ci-karim-assimov-5235   # окончательно (30 дней можно восстановить)
```
Скрин вывода «ничего не осталось» = teardown proof (иначе −2 балла).

---

## Если что-то пошло не так

| Симптом | Что делать |
|---|---|
| `Quota 'CPUS_ALL_REGIONS' exceeded` / 8 cores | шаг 1.2 (upgrade) или `max_nodes = 2` |
| Ingress без IP / 502 первые минуты | LB создаётся 3–7 мин, health checks должны стать HEALTHY: `kubectl -n canteen describe ingress canteen-menu` |
| `/readyz` 503 | `kubectl -n canteen logs deploy/canteen-menu`; проверь MySQL: `./scripts/ssh-db.sh primary 'sudo systemctl status mysql'` |
| MySQL не поднялся | `./scripts/ssh-db.sh primary 'sudo journalctl -t mysql-startup --no-pager \| tail -50'` |
| terraform destroy: network «in use» | удалить ingress/NEG: `kubectl -n canteen delete ingress --all`, подождать 2 мин, повторить; `gcloud compute network-endpoint-groups list` |
| CI: `terraform fmt` красный | `make fmt-tf` и commit |
| CI deploy: permission denied | проверь переменные `GCP_WIF_PROVIDER`, `GCP_CI_SA` и имя репо в bootstrap tfvars |

## Подготовка к защите (12 баллов = 4 вопроса)

Должен уметь построчно объяснить хотя бы: `infra/modules/database/files/mysql-startup.sh`,
`k8s/app/20-deployment.yaml`, `infra/modules/network/main.tf`, `.github/workflows/ci.yml`, `scripts/deploy.sh`.
Типовые вопросы: почему pod-range, а не service account в firewall для MySQL (alias IP); как секрет попадает в pod;
что будет при падении зоны b (control plane зональный!); как считается RPO/RTO; чем self-hosted хуже/лучше Cloud SQL;
зачем `maxUnavailable: 0` и `preStop sleep`; что делает HPA при 70 % и как CronJob меняет minReplicas.
