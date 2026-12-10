#!/bin/bash
# Restore test: newest logical backup from GCS -> a fresh, empty database
# canteen_restore on the primary (the replica is read-only), then compare row
# counts/checksums with the live table and time it against the RTO (1 h).
source "$(dirname "$0")/../lib.sh"
OUT="$EVIDENCE/drill-db-restore.txt"
{
  log "trigger a fresh backup on the primary (same job the 4-hourly timer runs)"
  on_db primary 'sudo systemctl start mysql-backup.service && sudo journalctl -u mysql-backup.service -n 3 --no-pager'
  LATEST=$(gcloud storage ls "gs://$PREFIX-backups/mysql/**" --project "$PROJECT_ID" | sort | tail -1)
  log "latest backup: $LATEST"
  gcloud storage ls -l "gs://$PREFIX-backups/mysql/**" --project "$PROJECT_ID" | tail -5
  T0=$(date +%s)
  on_db primary "set -e
    sudo mysql -e 'DROP DATABASE IF EXISTS canteen_restore; CREATE DATABASE canteen_restore;'
    TOKEN=\$(curl -sf -H 'Metadata-Flavor: Google' http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token | python3 -c 'import sys,json;print(json.load(sys.stdin)[\"access_token\"])')
    OBJ=\$(python3 -c 'import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1].split(\"/\",3)[3],safe=\"\"))' '$LATEST')
    curl -sf -H \"Authorization: Bearer \$TOKEN\" \"https://storage.googleapis.com/storage/v1/b/$PREFIX-backups/o/\$OBJ?alt=media\" | gunzip | sudo mysql canteen_restore
    echo live:     \$(sudo mysql -NBe 'SELECT COUNT(*) FROM canteen.items')
    echo restored: \$(sudo mysql -NBe 'SELECT COUNT(*) FROM canteen_restore.items')
    sudo mysql -e 'CHECKSUM TABLE canteen.items, canteen_restore.items'"
  T1=$(date +%s)
  log "restore duration: $((T1 - T0)) s (RTO target 3600 s)"
  log "snapshots of the data disks (every 4 h, kept 30 days):"
  gcloud compute snapshots list --project "$PROJECT_ID" --filter="labels.role=mysql-snapshot" \
    --format="table(name,sourceDisk.basename(),creationTimestamp,diskSizeGb,status)"
} 2>&1 | tee "$OUT"
