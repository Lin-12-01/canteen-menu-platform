#!/bin/bash
# Node failure drill: cordon + drain one node while users keep hitting the LB.
source "$(dirname "$0")/../lib.sh"
kube_ctx; OUT="$EVIDENCE/drill-node-failure.txt"
NODE="${1:-$(kubectl get pods -n "$NAMESPACE" -l app=canteen-menu -o jsonpath='{.items[0].spec.nodeName}')}"
{
  log "BEFORE"; kubectl get nodes -L topology.kubernetes.io/zone; kubectl -n "$NAMESPACE" get pods -o wide
  "$ROOT/scripts/drills/probe.sh" 150 "$EVIDENCE/probe-node-failure.txt" & PROBE=$!
  sleep 10
  log "cordon + drain $NODE"
  kubectl cordon "$NODE"
  kubectl drain "$NODE" --ignore-daemonsets --delete-emptydir-data --timeout=180s
  sleep 30
  log "AFTER (pods rescheduled)"; kubectl -n "$NAMESPACE" get pods -o wide
  wait $PROBE
  log "uncordon $NODE"; kubectl uncordon "$NODE"
} 2>&1 | tee "$OUT"
