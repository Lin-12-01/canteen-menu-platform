#!/bin/bash
# Fail BACK after the drill (documented procedure, 2-node setup):
#   1) take a fresh dump on the promoted node:  scripts/ssh-db.sh replica 'sudo systemctl start mysql-backup'
#   2) rebuild both DB VMs + data disks from code (clean primary/replica pair):
#        terraform -chdir=infra/envs/prod apply \
#          -replace='module.database.google_compute_disk.data["primary"]' \
#          -replace='module.database.google_compute_disk.data["replica"]' \
#          -replace='module.database.google_compute_instance_from_template.mysql["primary"]' \
#          -replace='module.database.google_compute_instance_from_template.mysql["replica"]'
#   3) load that dump into the new primary (same commands as db-restore-test.sh, into canteen)
#   4) point the app back to the primary IP: this script
source "$(dirname "$0")/../lib.sh"
kube_ctx
kubectl -n "$NAMESPACE" patch endpointslice mysql-primary-1 --type=json \
  -p "[{\"op\":\"replace\",\"path\":\"/endpoints/0/addresses/0\",\"value\":\"$DB_PRIMARY_IP\"}]"
kubectl -n "$NAMESPACE" get endpointslice mysql-primary-1 -o wide
