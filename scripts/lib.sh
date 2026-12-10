#!/bin/bash
# Shared helpers. Source me:  source "$(dirname "$0")/lib.sh"
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
set -a
# shellcheck source=../k8s/platform.env
source "$ROOT/k8s/platform.env"
set +a
EVIDENCE="$ROOT/docs/evidence"
mkdir -p "$EVIDENCE"

# Only these variables are substituted, so ${DB_PASSWORD} in the ConfigMap survives.
RENDER_VARS='${PROJECT_ID} ${REGION} ${PREFIX} ${NAMESPACE} ${APP_NAME} ${APP_OWNER} ${APP_GSA} ${BUCKET} ${LB_IP_NAME} ${SSL_CERT_NAME} ${SSL_POLICY} ${DB_PRIMARY_IP} ${DB_NAME} ${HPA_CPU_TARGET} ${PASSWORD_MIN_LENGTH} ${IMAGE} ${IMAGE_TAG} ${REPLICAS}'

render() { # render <dir-or-file>... -> multi-doc YAML on stdout
  local f
  for f in $(find "$@" -name '*.yaml' | sort); do
    envsubst "$RENDER_VARS" <"$f"
    echo "---"
  done
}

need() { for c in "$@"; do command -v "$c" >/dev/null || { echo "missing tool: $c" >&2; exit 1; }; done; }

ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }

log() { echo "[$(ts)] $*"; }

kube_ctx() { # point kubectl at the cluster (idempotent)
  gcloud container clusters get-credentials "$CLUSTER" --zone "$CLUSTER_LOCATION" --project "$PROJECT_ID" >/dev/null
}

lb_url() {
  local ip
  ip=$(gcloud compute addresses describe "$LB_IP_NAME" --global --project "$PROJECT_ID" --format='value(address)')
  echo "https://$ip"
}

db_vm() { echo "$PREFIX-mysql-$1"; }            # primary | replica
db_zone() { [ "$1" = primary ] && echo "${REGION}-b" || echo "${REGION}-c"; }

on_db() { # on_db primary|replica 'shell command'   (SSH through IAP, no public IP)
  gcloud compute ssh "$(db_vm "$1")" --zone "$(db_zone "$1")" --project "$PROJECT_ID" \
    --tunnel-through-iap --quiet --command "$2"
}
