#!/bin/bash
# Copies the bootstrap outputs into GitHub Actions repository VARIABLES (not secrets:
# they are identifiers, not credentials). Needs the gh CLI logged in to your account.
set -euo pipefail
cd "$(dirname "$0")/../infra/bootstrap"
WIF=$(terraform output -raw github_var_GCP_WIF_PROVIDER)
SA=$(terraform output -raw github_var_GCP_CI_SA)
echo "GCP_WIF_PROVIDER=$WIF"
echo "GCP_CI_SA=$SA"
if command -v gh >/dev/null; then
  gh variable set GCP_WIF_PROVIDER --body "$WIF"
  gh variable set GCP_CI_SA --body "$SA"
  gh variable set DEPLOY_ENABLED --body "${1:-false}"
  gh variable list
else
  echo "gh not installed: add the two values above + DEPLOY_ENABLED in GitHub -> Settings -> Secrets and variables -> Actions -> Variables"
fi
