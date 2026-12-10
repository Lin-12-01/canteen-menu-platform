#!/bin/bash
# DB failover drill (RTO 1 h, RPO 4 h):
#   write a marker row -> stop MySQL on the primary -> promote the replica
#   -> repoint the app (EndpointSlice) -> measure downtime and check the marker.
source "$(dirname "$0")/../lib.sh"
kube_ctx; OUT="$EVIDENCE/drill-db-failover.txt"; URL=$(lb_url)
{
  MARK="failover-marker-$(date +%s)"
  log "writing marker item $MARK through the LB"
  curl -sk -X POST "$URL/api/items" -H 'content-type: application/json' -d "{\"title\":\"$MARK\"}"; echo
  log "replica status before:"; on_db replica 'sudo mysql -e "SHOW REPLICA STATUS\G" | grep -E "Running|Seconds_Behind|Executed_Gtid"'
  "$ROOT/scripts/drills/probe.sh" 300 "$EVIDENCE/probe-db-failover.txt" & PROBE=$!
  sleep 5
  T0=$(date +%s)
  log "T0: primary FAILS (mysql stopped)"; on_db primary 'sudo systemctl stop mysql'
  log "promote replica"
  on_db replica 'sudo mysql -e "STOP REPLICA; RESET REPLICA ALL; SET PERSIST super_read_only=OFF; SET PERSIST read_only=OFF;" && sudo touch /var/lib/canteen/promoted && sudo mysql -e "SELECT @@hostname, @@read_only"'
  log "repoint app: mysql-primary -> $DB_REPLICA_IP"
  kubectl -n "$NAMESPACE" patch endpointslice mysql-primary-1 --type=json \
    -p "[{\"op\":\"replace\",\"path\":\"/endpoints/0/addresses/0\",\"value\":\"$DB_REPLICA_IP\"}]"
  until curl -sk -m 3 -o /dev/null -w '%{http_code}' "$URL/readyz" | grep -q 200; do sleep 1; done
  T1=$(date +%s)
  log "service restored: RTO measured = $((T1 - T0)) s (target 3600 s)"
  log "marker present on new primary?"; curl -sk "$URL/api/items?limit=100" | grep -o "$MARK" || echo "MARKER LOST"
  wait $PROBE || true
  echo "Old primary must now be rebuilt as a replica (scripts/drills/db-rebuild-old-primary.sh)."
} 2>&1 | tee "$OUT"
