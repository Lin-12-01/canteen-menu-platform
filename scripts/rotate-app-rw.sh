#!/bin/bash
# Zero-downtime rotation of app_rw (MySQL dual passwords):
#  1. new random password -> new Secret Manager version
#  2. ALTER USER ... RETAIN CURRENT PASSWORD   (old AND new both work)
#  3. redeploy current image -> pods roll one by one with the new password
#  4. ALTER USER ... DISCARD OLD PASSWORD
source "$(dirname "$0")/lib.sh"
kube_ctx; OUT="$EVIDENCE/rotation-app-rw.txt"
{
  NEW=$(python3 -c 'import secrets,string
a=string.ascii_letters+string.digits+"!#%*-_=+"
while True:
    p="".join(secrets.choice(a) for _ in range(24))
    if sum(c.isupper() for c in p)>1 and sum(c.islower() for c in p)>1 and sum(c.isdigit() for c in p)>1 and sum(c in "!#%*-_=+" for c in p)>1: print(p); break')
  printf '%s' "$NEW" | gcloud secrets versions add "$SECRET_APP_RW" --data-file=- --project "$PROJECT_ID"
  log "new version added"; gcloud secrets versions list "$SECRET_APP_RW" --project "$PROJECT_ID" --limit 3
  unset NEW
  # The VM reads the NEW version itself (its SA may read the secret) -> the password
  # never appears on a command line or in this terminal.
  on_db primary "set -e
    T=\$(curl -sf -H 'Metadata-Flavor: Google' http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token | python3 -c 'import sys,json;print(json.load(sys.stdin)[\"access_token\"])')
    PW=\$(curl -sf -H \"Authorization: Bearer \$T\" https://secretmanager.googleapis.com/v1/projects/$PROJECT_ID/secrets/$SECRET_APP_RW/versions/latest:access | python3 -c 'import sys,json,base64;print(base64.b64decode(json.load(sys.stdin)[\"payload\"][\"data\"]).decode(),end=\"\")')
    printf \"ALTER USER 'app_rw'@'10.55.64.0/255.255.192.0' IDENTIFIED BY '%s' RETAIN CURRENT PASSWORD;\" \"\$PW\" | sudo mysql
    echo 'dual password active (old + new)'"
  "$ROOT/scripts/drills/probe.sh" 180 "$EVIDENCE/probe-rotation.txt" & PROBE=$!
  TAG=$(kubectl -n "$NAMESPACE" get deploy canteen-menu -o jsonpath='{.spec.template.metadata.labels.version}')
  "$ROOT/scripts/deploy.sh" "$TAG"
  kubectl -n "$NAMESPACE" rollout restart deploy/canteen-menu && kubectl -n "$NAMESPACE" rollout status deploy/canteen-menu
  on_db primary "sudo mysql -e \"ALTER USER 'app_rw'@'10.55.64.0/255.255.192.0' DISCARD OLD PASSWORD;\""
  log "old password discarded"
  wait $PROBE || true
  # disable older versions so nobody can read them any more
  gcloud secrets versions list "$SECRET_APP_RW" --project "$PROJECT_ID" --filter="state=ENABLED" --format="value(name.basename())" | sort -n | head -n -1 |
    xargs -r -I{} gcloud secrets versions disable {} --secret "$SECRET_APP_RW" --project "$PROJECT_ID"
} 2>&1 | tee "$OUT"
