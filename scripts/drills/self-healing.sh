#!/bin/bash
# Self-healing demo: (1) kill a pod -> ReplicaSet replaces it;
# (2) delete a node VM -> the node pool's managed instance group recreates it.
source "$(dirname "$0")/../lib.sh"
kube_ctx; OUT="$EVIDENCE/drill-self-healing.txt"
{
  "$ROOT/scripts/drills/probe.sh" 420 "$EVIDENCE/probe-self-healing.txt" & PROBE=$!
  POD=$(kubectl -n "$NAMESPACE" get pods -l app=canteen-menu -o jsonpath='{.items[0].metadata.name}')
  log "1) deleting pod $POD"; kubectl -n "$NAMESPACE" delete pod "$POD" --wait=false
  sleep 20; kubectl -n "$NAMESPACE" get pods -o wide
  NODE=$(kubectl get nodes -o jsonpath='{.items[-1].metadata.name}')
  ZONE=$(kubectl get node "$NODE" -o jsonpath='{.metadata.labels.topology\.kubernetes\.io/zone}')
  log "2) deleting VM $NODE in $ZONE (like a hardware failure)"
  gcloud compute instances delete "$NODE" --zone "$ZONE" --project "$PROJECT_ID" --quiet
  for i in $(seq 1 30); do sleep 10; kubectl get nodes -L topology.kubernetes.io/zone; \
    kubectl get node "$NODE" >/dev/null 2>&1 && [ "$(kubectl get node "$NODE" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')" = True ] && break; done
  log "node is back:"; kubectl get nodes -L topology.kubernetes.io/zone; kubectl -n "$NAMESPACE" get pods -o wide
  wait $PROBE || true
} 2>&1 | tee "$OUT"
