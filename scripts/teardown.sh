#!/bin/bash
# Full teardown + proof that nothing billable is left.
#   scripts/teardown.sh          -> destroy the platform (prod), keep bootstrap
#   scripts/teardown.sh --all    -> ALSO bootstrap (registry, state bucket, WIF, budget) — after grading
source "$(dirname "$0")/lib.sh"
OUT="$EVIDENCE/teardown.txt"
{
  log "terraform destroy (platform)"
  # Let GKE delete the LB, NEGs and k8s-fw-* rules it created itself; otherwise
  # they keep the VPC "in use" and terraform cannot delete the network.
  if kube_ctx 2>/dev/null; then
    kubectl -n "$NAMESPACE" delete ingress --all --wait=true --timeout=300s || true
    kubectl -n "$NAMESPACE" delete svc canteen-menu --wait=true || true
    sleep 90
  fi
  time terraform -chdir="$ROOT/infra/envs/prod" destroy -auto-approve
  log "deleting auto-snapshots of the DB disks (kept by the schedule otherwise)"
  gcloud compute snapshots list --project "$PROJECT_ID" --filter="labels.role=mysql-snapshot" --format="value(name)" |
    xargs -r gcloud compute snapshots delete --project "$PROJECT_ID" --quiet
  if [ "${1:-}" = "--all" ]; then
    gcloud artifacts docker images list "$AR_REPO" --format='value(package)' 2>/dev/null | sort -u |
      xargs -r -I{} gcloud artifacts docker images delete {} --delete-tags --quiet || true
    terraform -chdir="$ROOT/infra/bootstrap" destroy -auto-approve
  fi
  log "what is left (should be empty):"
  for c in "compute instances list" "compute disks list" "compute snapshots list" "compute addresses list" \
           "compute forwarding-rules list" "compute target-https-proxies list" "compute backend-services list" \
           "compute routers list" "container clusters list" "compute networks list --filter=name!=default"; do
    echo "--- gcloud $c"; gcloud $c --project "$PROJECT_ID" 2>&1 | head -20
  done
  echo "--- buckets"; gcloud storage ls --project "$PROJECT_ID"
} 2>&1 | tee "$OUT"
