#!/bin/bash
# Roll back:  scripts/rollback.sh            -> previous revision (kubectl rollout undo)
#             scripts/rollback.sh <git-sha>  -> a specific immutable tag
source "$(dirname "$0")/lib.sh"
need gcloud kubectl
kube_ctx
before=$(kubectl -n "$NAMESPACE" get deploy canteen-menu -o jsonpath='{.spec.template.spec.containers[0].image}')
if [ -n "${1:-}" ]; then
  kubectl -n "$NAMESPACE" set image deploy/canteen-menu app="$AR_REPO/canteen-menu:$1"
  kubectl -n "$NAMESPACE" annotate deploy/canteen-menu kubernetes.io/change-cause="rollback to $1" --overwrite
else
  kubectl -n "$NAMESPACE" rollout undo deploy/canteen-menu
fi
kubectl -n "$NAMESPACE" rollout status deploy/canteen-menu --timeout=300s
after=$(kubectl -n "$NAMESPACE" get deploy canteen-menu -o jsonpath='{.spec.template.spec.containers[0].image}')
log "rollback: $before -> $after"
kubectl -n "$NAMESPACE" rollout history deploy/canteen-menu
