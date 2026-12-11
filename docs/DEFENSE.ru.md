---
title: "Шпаргалка к защите — CSS4005 canteen-menu"
subtitle: "Karim Asimov · S23067545 · презентация ~7 мин + демо, ответы на вопросы ~8 мин"
---

## 0. Утром, за 30–40 минут до защиты

1. WSL: `cd ~/canteen-menu-platform && git pull`
2. `gcloud auth login` (если попросит) → `./scripts/demo.sh 2`, Enter на шаге 2, должны быть видны 2 ноды → `Ctrl+C`.
3. Браузер, открыть вкладки:
   - https://34.160.94.88 (принять предупреждение о сертификате)
   - GitHub → Actions (зелёный `ci` и `rollback`)
   - Monitoring → Dashboards → *canteen-menu platform*
   - Monitoring → Alerting (6 политик)
   - Billing → Budgets ($15)
   - REPORT.pdf и слайды
4. Терминал WSL на весь экран, шрифт крупнее (`Ctrl` + колёсико).
5. **Не запускать** teardown, failover и zone-failure перед защитой.

**Если что-то сломалось во время демо:** спокойно скажи *"this is recorded in the evidence"* и покажи
`docs/evidence/<файл>.txt` или скрин в отчёте. Всё уже доказано заранее.

## 1. План на 7 минут (что говорить)

| Время | Слайд / действие | Главная мысль |
|---|---|---|
| 0:00 | Титул | "Canteen menu platform on GCP, my variant ci-karim-assimov-5235" |
| 0:30 | Вариант | 16 параметров, все применены, CI-тест `test_variant.py` ломает пайплайн, если значение изменить |
| 1:00 | Архитектура | LB → pods в 2 зонах → MySQL primary (b) → replica (c); GCS; NAT; всё private |
| 2:00 | Сеть и безопасность | 5 подсетей, 2 слоя firewall, БД недоступна из интернета (доказано) |
| 2:45 | Scaling | HPA 70 % + CronJob перед завтраком/обедом; k6: 61 624 запроса, 0 % ошибок, 2→8→2 |
| 3:30 | БД / бэкапы | RPO 4 h: снапшоты каждые 4 ч, mysqldump; restore за 6 с ≪ RTO 1 h |
| 4:00 | CI/CD | lint → tests → gitleaks → Terraform → Trivy → build → deploy с auto-undo → smoke; WIF без ключей |
| 4:30 | **Демо** `./scripts/demo.sh` | шаги 2, 3, 4, 6 (удаляю под), 8 — около 2,5 мин |
| 7:00 | Стоимость и итог | ≈ $0.24/ч, потрачено ≈ $1, бюджет-алерты; уроки: e2-medium, PromQL-алерты, firewall для pod IP |

## 2. Ключевые цифры (выучить)

| Что | Цифра |
|---|---|
| VPC | 10.55.0.0/16; public .0/24, db .8/24, app nodes 16/20, services 32/20, pods 64/18 |
| БД | primary 10.55.8.10 (b), replica 10.55.8.11 (c), lag 0 s |
| LB IP | 34.160.94.88 |
| Ноды | 2 × e2-standard-2 (2 vCPU / 8 GB), по одной на зону; квота trial 8 vCPU |
| HPA | target 70 %, min 2, max 8; scale-up 4 пода / 30 с, scale-down 1 под / мин после 5 мин |
| CronJob | 07:45 → min 3, 09:45 → 2, 11:40 → 4, 14:30 → 2 (Asia/Almaty, пн–сб) |
| k6 | 60 VUs, 15 мин, 61 624 req, 0.00 % fail, p95 169 ms, 68.5 req/s |
| Node drain | 166 запросов, 0 ошибок, outage 0.0 s |
| Restore | 9 = 9 строк, checksum совпал, 6 s (RTO 3600 s) |
| Signed URL | 200 сразу → 403 без подписи → 400 ExpiredToken через 70 с |
| Terraform | bootstrap 24 ресурса; первый apply 11 мин 47 с; повторный 4 мин 40 с |
| Trivy image | 47 HIGH, 0 CRITICAL, все в Debian base, фикса нет (fix_deferred) |
| Стоимость | ≈ $175/мес 24/7 (≈ $0.24/ч); потрачено ≈ $1; бюджет $15 |

## 3. Вероятные вопросы и ответы

**Q1. Why GKE Standard zonal, not regional or Autopilot?**
Regional стоит $0.10/ч за control plane (≈ $73/мес), а один zonal-кластер покрывается free-tier кредитом. Autopilot тоже
бесплатный по fee, но там нет нод, которые можно drain/удалить, а значит не показать node failure и node-level scaling.
Минус zonal: если упадёт зона b, упадёт control plane. Трафик при этом продолжит идти (поды в зоне c живы), но менять
кластер будет нельзя. В проде я бы взял regional.

**Q2. How does a request reach the database?**
Браузер → global HTTPS LB (34.160.94.88) → NEG (container-native, сразу в IP пода, без kube-proxy) → под `canteen-menu`
→ Service `mysql-primary`, у которого нет selector, только EndpointSlice с IP 10.55.8.10 → MySQL на VM. Firewall
пропускает 3306 только из pod range 10.55.64.0/18.

**Q3. Why does the firewall rule use the pod CIDR and not a service account/tag?**
Поды получают alias IP из secondary range. GCP firewall сопоставляет source tag/SA только с primary IP VM (ноды), а не
с alias IP. Поэтому правило по SA ноды не сработало бы для подов. Pod range — это только app tier, а не вся VPC.
Плюс второй слой: firewall policy `db-guard` с enforcement `BEFORE_CLASSIC_FIREWALL` запрещает всё остальное в db subnet
и пишет логи (видно `DENIED 10.55.0.2 → 10.55.8.10:3306`).

**Q4. Prove the DB is not reachable from the internet.**
У VM нет external IP. С ноутбука 34.160.94.88:3306 → timeout. Из временной VM в public subnet → BLOCKED. Из пода → OPEN.
Файл `docs/evidence/db-unreachable.txt`, в демо шаг 4.

**Q5. How do RPO 4 h and RTO 1 h hold?**
RPO: снапшоты диска данных каждые 4 ч (хранение 30 дней) + `mysqldump --single-transaction` каждые 4 ч в GCS + реплика с
lag 0 с. Максимальная потеря данных ≤ 4 ч, обычно секунды. RTO: restore из дампа занял 6 с; failover — это скрипт:
остановить primary, промоутить реплику, поменять один IP в EndpointSlice (меньше 2 минут).

**Q6. How does failover work exactly?** (`scripts/drills/db-failover.sh`)
1. Записать marker row.
2. Остановить primary.
3. На реплике: `STOP REPLICA; RESET REPLICA ALL; SET GLOBAL super_read_only=OFF, read_only=OFF`.
4. `kubectl patch` EndpointSlice `mysql-primary` → 10.55.8.11.
5. Проверить `/readyz` и что marker на месте.

Приложение не передеплоивается: оно ходит по DNS-имени Service. Fail-back: `db-rebuild-old-primary.sh` делает старый
primary репликой. Автоматического failover нет: это минус self-hosted, в Cloud SQL HA он встроен.

**Q7. Why async replication, not semi-sync/group replication?**
Async проще и не тормозит запись при сетевых задержках между зонами. Минус: при аварии могут потеряться последние
транзакции, но lag 0 с, а RPO 4 ч допускает это с большим запасом. GTID упрощает переключение
(`SOURCE_AUTO_POSITION=1`, не нужно искать binlog-позицию).

**Q8. Self-hosted MySQL vs Cloud SQL?**
Self-hosted дешевле (≈ $30 против $50–60 для HA) и даёт полный контроль, но всё на мне: патчи, бэкапы, проверка
restore, failover, мониторинг, TLS. Cloud SQL HA: автоматический failover ~60 с, PITR, патчи в maintenance window.
Для реальной столовой я бы выбрал Cloud SQL.

**Q9. How are secrets handled? Where is the DB password?**
Terraform генерирует `random_password` (24 символа, ≥ 2 спецсимвола) → Secret Manager. VM читает секрет при загрузке
своей SA → файл `/etc/mysql/canteen/*.pw` (root, 0400). Для подов CI в момент деплоя создаёт K8s Secret из Secret
Manager, он монтируется файлом (0440), приложение читает через `DB_PASSWORD_FILE`. В git, образе и metadata секретов нет
(это проверяет gitleaks). Пароли есть в tfstate, но state лежит в приватном versioned bucket.

**Q10. How does GitHub Actions access GCP without a key?**
Workload Identity Federation: GitHub выдаёт OIDC-токен, GCP pool/provider принимает только токены с
`repository == Lin-12-01/canteen-menu-platform` и обменивает их на короткий (~1 ч) токен SA `…-ci`. JSON-ключей нет,
поэтому утечь нечему. Роли CI: AR writer, `container.developer`, доступ к двум секретам. Compute-прав нет, поэтому
smoke test берёт IP из Ingress.

**Q11. What does the pipeline do and what blocks a bad change?**
ruff → pytest (37 тестов, включая вариант и парольную политику) → gitleaks (вся история) → `terraform fmt`/`validate` +
Trivy IaC → docker build → Trivy image (падает на fixable CRITICAL) → push тега = git SHA (immutable) → `deploy.sh` →
`rollout status`; если rollout не прошёл, автоматически `rollout undo` и красный job → smoke test `/info` через LB.
На PR всё проверяется, но push/deploy не делаются.

**Q12. How do you roll back?**
Workflow `rollback.yml` (кнопка в Actions) → `rollout undo` к предыдущей ревизии или к конкретному тегу. Отработал за
1 мин 7 с. `rollout history` показывает ревизии с git SHA.

**Q13. Why immutable tags?**
Тег = commit SHA, перезаписать его нельзя. Всегда известно, какой код запущен (`/info` показывает SHA), а откат
однозначен. С `latest` не понять, что работает, и кэш нод может отдать старый образ.

**Q14. How does scaling match "scheduled-peaks"?**
Нагрузка в столовой предсказуема (завтрак, обед). HPA реагирует на CPU (70 %), но с задержкой. CronJob заранее
поднимает `minReplicas` (3 перед завтраком, 4 перед обедом), поэтому поды уже тёплые, когда приходят люди. После пика
минимум возвращается к 2. Cluster autoscaler ограничен 2 нодами из-за квоты 8 vCPU; 8 подов по 100m помещаются.

**Q15. HPA percent — of what?**
Процент от **request** CPU (100m). 191 % значит ≈ 191m на под. Поэтому requests важны: без них HPA не работает.

**Q16. Why did the second pod stay Pending during the node drain?**
`topologySpreadConstraints` с `DoNotSchedule` и maxSkew 1: два пода в одной зоне не допускаются. При одной живой ноде
второй под ждёт. Сервис при этом работал (PDB `minAvailable 1`, 0 ошибок). Это сознательный выбор: гарантия зональной
отказоустойчивости важнее временной ёмкости. Альтернатива — `ScheduleAnyway`.

**Q17. Readiness vs liveness vs startup probe?**
- **startup:** даёт приложению время запуститься и до своего успеха отключает liveness.
- **liveness `/healthz`:** если провалилась, kubelet перезапускает контейнер.
- **readiness `/readyz`:** проверяет и БД. Если провалилась, под убирается из LB, но не перезапускается.

LB health check тоже смотрит `/readyz`. `preStop sleep 15` даёт LB время убрать под до остановки, поэтому при rollout
нет 502.

**Q18. How is the container hardened?**
uid 10001 (не root), read-only root FS, все capabilities сброшены, `allowPrivilegeEscalation: false`, seccomp
RuntimeDefault, namespace с PSA `restricted`, multi-stage slim image, apt upgrade при сборке.

**Q19. How is the VM hardened?**
Нет public IP. SSH только через IAP + OS Login, `PasswordAuthentication no`, project SSH keys заблокированы.
unattended-upgrades. mysqld от пользователя `mysql`, 3306 слушает только internal IP, mysqlx выключен. Shielded VM.
Файлы паролей root 0400.

**Q20. Trivy found 47 HIGH — why is it green?**
Все 47 — в пакетах Debian 13 базового образа (util-linux, libsystemd, ncurses…) со статусом *affected / fix_deferred*:
исправленной версии ещё нет, обновить нечего. В Python-пакетах 0. Гейт падает на **fixable CRITICAL**, а таких 0.
Образ пересобирается и сканируется на каждом push. Альтернатива: distroless или Alpine (меньше пакетов, меньше CVE).

**Q21. Trivy IaC HIGH "master authorized networks disabled"?**
Принятый риск: GitHub-hosted runner меняет IP, белый список не составить. API всё равно требует Google IAM. Правильный
фикс: private endpoint + self-hosted runner внутри VPC. Ещё 2 HIGH — false positive (ключ `PASSWORD_MIN_LENGTH` в
ConfigMap со значением 14 — не секрет).

**Q22. Signed URL — how and why?**
Bucket приватный (public access prevention). Приложение подписывает V4 URL через IAM `signBlob` (своей SA через
Workload Identity, без key-файла). URL действует TTL секунд (30–900). Проверено: 200 → без подписи 403 → после
истечения 400 ExpiredToken.

**Q23. Workload Identity — what is it?**
KSA `canteen/canteen-menu` привязан к GSA `…-app`. Под получает Google-токен этой GSA через metadata server ноды.
Ключей нет, и у каждого приложения своя минимальная роль (только `items/` в bucket).

**Q24. Terraform state — where and why two layers?**
`bootstrap` (локальный state): создаёт то, что нужно до всего остального — bucket для state, AR, WIF, budget. `prod`:
state в GCS bucket (versioning — можно откатить state, есть locking). Слои разделены, чтобы `destroy` платформы не удалил
bucket со state и CI-идентичность.

**Q25. What happens with `terraform destroy`? How fast is rebuild?**
`teardown.sh` сначала удаляет Ingress (иначе LB/NEG, созданные GKE, не дадут удалить сеть), делает финальные снапшоты,
затем `terraform destroy`. Сборка с нуля: apply ≈ 12 мин + `k8s-bootstrap` + деплой ≈ 5 мин.

**Q26. Monitoring — what alerts, and why two phases?**
6 алертов: CPU > 60 %, 5xx > 10/мин, p95 > 0.5 s, `db_up = 0`, replica lag > 60 s, disk > 80 %. PromQL-алерты нельзя
создать, пока метрика не существует (первый apply упал с "metric invalid"), поэтому `make alerts` — вторая фаза. Алерт на
диск отфильтрован на `/dev/sd*`: snap loop-устройства всегда заполнены на 100 %.

**Q27. How do you trace one request?**
LB добавляет `X-Cloud-Trace-Context`. Приложение пишет его в лог как `logging.googleapis.com/trace` вместе с
`request_id`. В Logs Explorer по одному trace видны запись LB и запись приложения.

**Q28. Cost — how do you stay under $15?**
24/7 ≈ $175/мес, поэтому платформа живёт только на время работы и демо (≈ $0.24/ч) и удаляется после оценки. Бюджет $15
с алертами 50/80/90/100 % + forecast. Экономия: zonal GKE (−$73), один NAT, Private Google Access, исключены логи
проб, NEARLINE lifecycle. Дальше можно: Spot-ноды (−60–90 %), убрать forwarding rule на 80 порт.

**Q29. What was hardest / what would you change?**
e2-medium не хватило CPU (system pods) → e2-standard-2; PromQL-алерты → две фазы; firewall для pod IP; у CI нет
compute-прав → IP беру из Ingress (не расширял права). В следующий раз: домен + managed cert, regional GKE, Cloud SQL HA,
private endpoint.

**Q30. Did you write it yourself?**
Честно: AI помогал писать шаблоны (Terraform, манифесты, скрипты). Я сам всё запускал, разбирал каждую ошибку (см. Q29)
и могу объяснить любой файл. Это указано в отчёте, §14.

## 4. Разбор ключевых файлов простыми словами

### `infra/modules/network/main.tf`
- `google_compute_network` — VPC с `auto_create_subnetworks = false` (сам задаю подсети).
- `google_compute_subnetwork` × 3 (public, db, app); у app два `secondary_ip_range`: pods 10.55.64.0/18 и services
  10.55.32.0/20. `private_ip_google_access = true`, чтобы ходить в Google API без интернета.
- `google_compute_router` + `google_compute_router_nat` — один NAT на регион: приватные ноды/VM качают обновления.
- `google_compute_firewall` — правила из таблицы §3 отчёта, `deny-all` с `log_config`.
- `google_compute_network_firewall_policy` + rules + association — второй слой для db subnet.
- `google_compute_global_address` — статический IP LB; `tls_private_key` + `tls_self_signed_cert` →
  `google_compute_ssl_certificate`; `google_compute_ssl_policy` MODERN, TLS 1.2.

### `infra/modules/database/files/mysql-startup.sh` (по шагам)
1. Читает metadata: роль (primary/replica), IP.
2. Форматирует диск данных, если он пустой, монтирует и делает bind-mount в `/var/lib/mysql`.
3. `apt install mysql-server`, unattended-upgrades, Ops Agent (с ретраями).
4. Читает пароли из Secret Manager (`gcloud secrets versions access`) в файлы 0400.
5. Пишет `my.cnf`: `server_id`, `gtid_mode=ON`, `bind-address` = internal IP, `validate_password` 14/MEDIUM,
   пользователь `repl` с `REQUIRE SSL`.
6. Primary: создаёт БД, пользователей и роли (§7). Replica: `CHANGE REPLICATION SOURCE TO … SOURCE_SSL=1,
   SOURCE_AUTO_POSITION=1; START REPLICA`, `super_read_only`.
7. systemd timer `mysql-backup` каждые 4 ч: mysqldump → gzip → `gs://…-backups/mysql/<host>/`.

Идемпотентность: каждый шаг проверяет, сделан ли он уже, поэтому перезагрузка ничего не ломает.

### `k8s/app/20-deployment.yaml`
- `replicas: ${REPLICAS}` — deploy сохраняет текущее число, которое выставил HPA (минимум 2).
- `strategy: maxSurge 1, maxUnavailable 0` — сначала новый под, потом удаление старого.
- `topologySpreadConstraints` по `topology.kubernetes.io/zone`, `DoNotSchedule`.
- `securityContext`: runAsNonRoot, 10001, readOnlyRootFilesystem, drop ALL.
- `resources`: requests 100m/128Mi (на них смотрит HPA), limits 500m/256Mi.
- `startupProbe` / `livenessProbe` `/healthz`, `readinessProbe` `/readyz`; `lifecycle.preStop sleep 15`.
- `volumes`: secret `canteen-menu-secrets` (mode 0440) + emptyDir `/tmp` (rootfs read-only).
- `serviceAccountName: canteen-menu` — KSA для Workload Identity.

### `k8s/app/40-scaling.yaml`
- HPA `autoscaling/v2`: CPU `averageUtilization: 70`, min 2, max 8, `behavior` (быстро вверх, медленно вниз).
- PDB `minAvailable: 1`.
- 4 CronJob с `timeZone: Asia/Almaty`: контейнер шлёт PATCH в Kubernetes API (`/apis/autoscaling/v2/.../horizontalpodautoscalers`)
  с новым `minReplicas`. Права — у SA `hpa-scheduler` через Role, только на patch этого HPA.

### `.github/workflows/ci.yml` + `scripts/deploy.sh`
- Jobs: `lint-test` (ruff, pytest) ∥ `secret-scan` (gitleaks) ∥ `iac` (fmt, validate, Trivy config) → `build` (build, Trivy,
  auth через WIF, push если тега ещё нет) → `deploy` (только main, `DEPLOY_ENABLED=true`).
- `deploy.sh`: get-credentials → секреты из Secret Manager → `kubectl create secret … --dry-run | apply` → `render` манифестов
  (envsubst) → `kubectl apply` → `rollout status --timeout` → если ошибка, `rollout undo` и exit 1.

## 5. Если спросят «покажи…»

| Просьба | Где |
|---|---|
| вариант | `infra/envs/prod/terraform.tfvars`, `k8s/platform.env`, `tests/test_variant.py` |
| firewall | `infra/modules/network/main.tf`, `docs/evidence/firewall-*.txt` |
| пароли/роли | `mysql-startup.sh`, `app/sql/mysql_roles.sql`, `docs/evidence/db-roles-and-password-policy.txt` |
| бэкапы | `docs/evidence/snapshot-policy.txt`, `drill-db-restore.txt`, Compute → Snapshots |
| IAM | `infra/modules/security/main.tf`, `docs/evidence/iam-project.txt` |
| алерты/дашборд | `infra/modules/monitoring/main.tf`, консоль Monitoring |
| ADR | `docs/adr/0001…0006` |
