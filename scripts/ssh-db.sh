#!/bin/bash
# Shell on a DB VM through Identity-Aware Proxy (the VM has no public IP):
#   scripts/ssh-db.sh primary            interactive
#   scripts/ssh-db.sh replica 'sudo mysql -e "SHOW REPLICA STATUS\G"'
source "$(dirname "$0")/lib.sh"
ROLE="${1:-primary}"
if [ -n "${2:-}" ]; then on_db "$ROLE" "$2"; else
  gcloud compute ssh "$(db_vm "$ROLE")" --zone "$(db_zone "$ROLE")" --project "$PROJECT_ID" --tunnel-through-iap
fi
