#!/bin/bash
# Deploy an image tag (used by CI and by hand):  scripts/deploy.sh <git-sha>
#  1. Secret from Secret Manager -> Kubernetes Secret (never stored in git)
#  2. apply manifests with the immutable image tag
#  3. wait for readiness; if the rollout fails -> automatic rollback, exit 1
source "$(dirname "$0")/lib.sh"
need gcloud kubectl envsubst
IMAGE_TAG="${1:?usage: deploy.sh <image-tag>}"
IMAGE="$AR_REPO/canteen-menu:$IMAGE_TAG"
kube_ctx
REPLICAS=$(kubectl -n "$NAMESPACE" get deploy canteen-menu -o jsonpath='{.spec.replicas}' 2>/dev/null || true)
[ "${REPLICAS:-0}" -ge 2 ] 2>/dev/null || REPLICAS=2
export IMAGE IMAGE_TAG REPLICAS

log "creating Secret canteen-menu-secrets from Secret Manager"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT; chmod 700 "$tmp"
gcloud secrets versions access latest --secret "$SECRET_APP_KEY" --project "$PROJECT_ID" >"$tmp/secret-key"
gcloud secrets versions access latest --secret "$SECRET_APP_RW" --project "$PROJECT_ID" >"$tmp/db-password"
kubectl -n "$NAMESPACE" create secret generic canteen-menu-secrets \
  --from-file=secret-key="$tmp/secret-key" --from-file=db-password="$tmp/db-password" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
rm -rf "$tmp"

log "applying manifests for $IMAGE"
render "$ROOT/k8s/app" | kubectl apply -f -

log "waiting for rollout (readiness gate)"
if ! kubectl -n "$NAMESPACE" rollout status deploy/canteen-menu --timeout=300s; then
  log "ROLLOUT FAILED -> rolling back to the previous ReplicaSet"
  kubectl -n "$NAMESPACE" rollout undo deploy/canteen-menu
  kubectl -n "$NAMESPACE" rollout status deploy/canteen-menu --timeout=300s
  exit 1
fi
kubectl -n "$NAMESPACE" rollout history deploy/canteen-menu | tail -5
kubectl -n "$NAMESPACE" get pods -o wide -l app=canteen-menu
