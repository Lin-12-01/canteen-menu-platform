#!/bin/bash
# Zone failure drill: remove zone B from the node pool (its nodes are deleted),
# watch pods move to zone A while the site keeps serving, then add zone B back.
source "$(dirname "$0")/../lib.sh"
kube_ctx; OUT="$EVIDENCE/drill-zone-failure.txt"
ZONE_A="${REGION}-b"; ZONE_B="${REGION}-c"
{
  log "BEFORE"; kubectl get nodes -L topology.kubernetes.io/zone; kubectl -n "$NAMESPACE" get pods -o wide
  "$ROOT/scripts/drills/probe.sh" 600 "$EVIDENCE/probe-zone-failure.txt" & PROBE=$!
  sleep 10
  log "simulating loss of $ZONE_B: node pool -> $ZONE_A only"
  time gcloud container node-pools update "$PREFIX-pool" --cluster "$CLUSTER" --zone "$CLUSTER_LOCATION" \
    --project "$PROJECT_ID" --node-locations "$ZONE_A" --quiet
  log "DURING"; kubectl get nodes -L topology.kubernetes.io/zone; kubectl -n "$NAMESPACE" get pods -o wide
  kubectl -n "$NAMESPACE" get events --sort-by=.lastTimestamp | tail -20
  wait $PROBE || true
  log "restoring $ZONE_B"
  gcloud container node-pools update "$PREFIX-pool" --cluster "$CLUSTER" --zone "$CLUSTER_LOCATION" \
    --project "$PROJECT_ID" --node-locations "$ZONE_A,$ZONE_B" --quiet
  kubectl get nodes -L topology.kubernetes.io/zone
  log "re-spread pods across zones"; kubectl -n "$NAMESPACE" rollout restart deploy/canteen-menu
  kubectl -n "$NAMESPACE" rollout status deploy/canteen-menu; kubectl -n "$NAMESPACE" get pods -o wide
} 2>&1 | tee "$OUT"
