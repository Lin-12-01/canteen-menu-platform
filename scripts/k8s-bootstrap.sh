#!/bin/bash
# One-time (per cluster build) steps done by a HUMAN cluster admin:
#   namespace + Pod Security, ServiceAccounts, RBAC, DB endpoint.
# CI cannot do these on purpose (its role has no RBAC rights).
source "$(dirname "$0")/lib.sh"
need gcloud kubectl envsubst
kube_ctx
render "$ROOT/k8s/rbac" | kubectl apply -f -
render "$ROOT/k8s/platform" | kubectl apply -f -
kubectl -n "$NAMESPACE" get sa,role,rolebinding,svc,endpointslice
