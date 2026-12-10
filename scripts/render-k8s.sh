#!/bin/bash
# Print the rendered manifests (for review / kubectl diff):  scripts/render-k8s.sh k8s/app <tag>
source "$(dirname "$0")/lib.sh"
IMAGE_TAG="${2:-REPLACE_ME}"
IMAGE="$AR_REPO/canteen-menu:$IMAGE_TAG"
REPLICAS=2
export IMAGE IMAGE_TAG REPLICAS
render "${1:-$ROOT/k8s}"
