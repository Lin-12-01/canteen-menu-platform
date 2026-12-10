#!/bin/bash
# Proves: DB port is NOT reachable from the internet nor from the public tier,
# and IS reachable from the app tier (pods).
source "$(dirname "$0")/../lib.sh"
kube_ctx; OUT="$EVIDENCE/db-unreachable.txt"
PROBE_VM="$PREFIX-public-probe"; ZONE="${REGION}-b"
{
  log "1) DB VMs have no external IP (no accessConfigs):"
  gcloud compute instances list --project "$PROJECT_ID" --filter="labels.role=mysql" \
    --format="table(name,zone.basename(),networkInterfaces[0].networkIP,networkInterfaces[0].accessConfigs[0].natIP:label=EXTERNAL_IP)"
  log "2) from the INTERNET (this laptop) to the LB IP on 3306 -> must time out"
  LBIP=$(gcloud compute addresses describe "$LB_IP_NAME" --global --project "$PROJECT_ID" --format='value(address)')
  timeout 8 bash -c "</dev/tcp/$LBIP/3306" && echo "OPEN (BAD)" || echo "3306 on $LBIP: closed/timeout (GOOD)"
  log "3) from the PUBLIC tier: temporary VM in $PREFIX-public (tag iap-ssh, no external IP)"
  gcloud compute instances create "$PROBE_VM" --zone "$ZONE" --project "$PROJECT_ID" --machine-type e2-micro \
    --subnet "$PREFIX-public" --no-address --tags "$PREFIX-iap-ssh" --image-family debian-12 --image-project debian-cloud \
    --shielded-secure-boot --metadata enable-oslogin=TRUE --quiet
  sleep 40
  gcloud compute ssh "$PROBE_VM" --zone "$ZONE" --project "$PROJECT_ID" --tunnel-through-iap --quiet --command \
    "timeout 5 bash -c '</dev/tcp/$DB_PRIMARY_IP/3306' && echo 'public -> db:3306 OPEN (BAD)' || echo 'public -> db:3306 BLOCKED (GOOD)'"
  gcloud compute instances delete "$PROBE_VM" --zone "$ZONE" --project "$PROJECT_ID" --quiet
  log "4) from the APP tier (a pod) -> must be open"
  POD=$(kubectl -n "$NAMESPACE" get pods -l app=canteen-menu -o jsonpath='{.items[0].metadata.name}')
  kubectl -n "$NAMESPACE" exec "$POD" -- python -c "import socket; s=socket.create_connection(('$DB_PRIMARY_IP',3306),3); print('pod -> db:3306 OPEN (expected)')"
  log "5) firewall policy deny log entries (last 10):"
  gcloud logging read 'jsonPayload.rule_details.reference:"db-guard" OR jsonPayload.rule_details.reference:"deny-all-ingress"' \
    --project "$PROJECT_ID" --limit 10 --freshness 1h --format='table(timestamp,jsonPayload.connection.src_ip,jsonPayload.connection.dest_ip,jsonPayload.connection.dest_port,jsonPayload.disposition)' || true
} 2>&1 | tee "$OUT"
