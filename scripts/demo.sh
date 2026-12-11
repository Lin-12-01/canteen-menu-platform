#!/bin/bash
# Live defense demo, ~6 minutes. Press Enter to run each step.
#   ./scripts/demo.sh          all steps
#   ./scripts/demo.sh 5        start from step 5
# Read-only except step 6 (deletes ONE app pod; the Deployment recreates it).
source "$(dirname "$0")/lib.sh"
set +e
FROM="${1:-1}"
B=$'\e[1;36m'; G=$'\e[1;32m'; N=$'\e[0m'

step() { # step <n> <title> <what to say>
  N_STEP=$1
  [ "$N_STEP" -lt "$FROM" ] && return 1
  echo; echo "${B}━━━ STEP $1/9 — $2 ━━━${N}"
  echo "${G}SAY:${N} $3"
  read -rp "  [Enter] run, [s] skip: " a
  [ "$a" = s ] && return 1
  return 0
}
run() { echo "\$ $*"; eval "$@"; }

kube_ctx
URL=$(lb_url)

if step 1 "Variant + who I am" "This is my variant: prefix ci-karim-assimov-5235, VPC 10.55.0.0/16, MySQL self-hosted, HPA 70%, budget 15 dollars."; then
  run "grep -E 'PROJECT_ID|PREFIX|HPA_CPU_TARGET|PASSWORD_MIN_LENGTH|DB_PRIMARY_IP' k8s/platform.env"
  run "curl -sk $URL/info | python3 -m json.tool"
fi

if step 2 "Cluster in two zones" "GKE Standard, private nodes, one node in zone b and one in zone c. Pods are spread across zones."; then
  run "kubectl get nodes -L topology.kubernetes.io/zone"
  run "kubectl -n $NAMESPACE get pods -o wide"
fi

if step 3 "Load balancer + HTTPS" "Global HTTPS load balancer on a static IP. HTTP redirects to HTTPS, TLS 1.2+, self-signed cert because I have no domain."; then
  run "curl -s -o /dev/null -w 'http  -> %{http_code} %{redirect_url}\n' http://${URL#https://}/"
  run "curl -skv $URL/healthz 2>&1 | grep -E 'SSL connection|subject:|HTTP/2 200'"
  run "curl -sk $URL/api/items | python3 -c 'import sys,json;[print(i[\"id\"],i[\"title\"],\"—\",i[\"description\"]) for i in json.load(sys.stdin)]'"
fi

if step 4 "Database is private" "MySQL VMs have no public IP. Port 3306 from the internet times out. Only the pod range can reach it. Replica lag is zero."; then
  run "gcloud compute instances list --project $PROJECT_ID --filter='name~mysql' --format='table(name,zone.basename(),networkInterfaces[0].networkIP,networkInterfaces[0].accessConfigs[0].natIP:label=EXTERNAL_IP)'"
  run "timeout 5 bash -c '</dev/tcp/${URL#https://}/3306' && echo OPEN || echo '3306 from internet: closed/timeout (GOOD)'"
  run "./scripts/ssh-db.sh replica 'sudo mysql -e \"SHOW REPLICA STATUS\\G\" | grep -E \"Running:|Behind\"' 2>/dev/null"
fi

if step 5 "Scaling for scheduled peaks" "HPA keeps CPU at 70%, min 2 max 8. Four CronJobs raise the minimum before breakfast and lunch and lower it after. In the load test it scaled 2 to 8 and back."; then
  run "kubectl -n $NAMESPACE get hpa"
  run "kubectl -n $NAMESPACE get cronjob"
fi

if step 6 "Self-healing (live)" "I delete one pod right now while a probe hits the load balancer. Kubernetes recreates it; users see no errors."; then
  ./scripts/drills/probe.sh 40 /tmp/demo-probe.txt &
  PROBE=$!
  sleep 3
  POD=$(kubectl -n "$NAMESPACE" get pods -l app=canteen-menu -o jsonpath='{.items[0].metadata.name}')
  run "kubectl -n $NAMESPACE delete pod $POD --wait=false"
  for _ in 1 2 3 4 5 6; do sleep 5; kubectl -n "$NAMESPACE" get pods -l app=canteen-menu --no-headers; echo; done
  wait $PROBE
fi

if step 7 "Storage: signed URL" "Files bucket is private. The app gives a V4 signed URL that works for a short time; the plain URL is 403."; then
  ID=$(curl -sk "$URL/api/items" | python3 -c 'import sys,json;print([i["id"] for i in json.load(sys.stdin) if i.get("attachment_name")][0])' 2>/dev/null)
  if [ -n "$ID" ]; then
    S=$(curl -sk "$URL/api/items/$ID/attachment-url?ttl=60" | python3 -c 'import sys,json;print(json.load(sys.stdin)["url"])')
    echo "signed: ${S:0:110}..."
    run "curl -s -o /dev/null -w 'signed URL   -> HTTP %{http_code}\n' '$S'"
    run "curl -s -o /dev/null -w 'unsigned URL -> HTTP %{http_code}\n' '${S%%\?*}'"
    echo "(after 60 s the same signed URL returns 400 ExpiredToken — see docs/evidence/signed-url.txt)"
  else
    echo "no item with attachment; showing saved evidence"; cat docs/evidence/signed-url.txt
  fi
fi

if step 8 "CI/CD + rollback" "Every push: lint, tests, gitleaks, Terraform validate, Trivy, build, push immutable SHA tag, deploy with auto-undo, smoke test. Rollback is one workflow."; then
  run "kubectl -n $NAMESPACE rollout history deploy/canteen-menu"
  run "gh run list --limit 5 2>/dev/null || echo 'open GitHub → Actions'"
fi

if step 9 "Backups, restore, cost" "Snapshots every 4 hours kept 30 days, plus mysqldump to GCS. Restore test took 6 seconds against RTO 1 hour. Budget alert at 15 dollars."; then
  run "gcloud compute resource-policies describe $PREFIX-mysql-snapshots --region $REGION --project $PROJECT_ID --format='yaml(snapshotSchedulePolicy.schedule,snapshotSchedulePolicy.retentionPolicy)'"
  run "gcloud compute snapshots list --project $PROJECT_ID --format='table(name,sourceDisk.basename(),creationTimestamp.date(),status)'"
  run "grep -E 'live|restored|Checksum|items|duration' docs/evidence/drill-db-restore.txt"
fi

echo; echo "${G}Demo finished. Browser tabs: dashboard, alerting, budget, GitHub Actions.${N}"
