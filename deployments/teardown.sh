#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# teardown.sh — Tear down K3s cluster for a given environment
# Usage:  ./deployments/teardown.sh <local-testing|lab-testing|production>
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DEPLOY_ENV="${1:-}"

if [[ -z "$DEPLOY_ENV" ]]; then
  echo "Usage: $0 <local-testing|lab-testing|production>"
  exit 1
fi

ENV_CONFIG="$SCRIPT_DIR/$DEPLOY_ENV/env.config"
if [[ ! -f "$ENV_CONFIG" ]]; then
  echo "Error: env.config not found at $ENV_CONFIG"
  exit 1
fi

echo "============================================"
echo " K3s IaC — Teardown ($DEPLOY_ENV)"
echo " WARNING: This will destroy the cluster!"
echo " Backup namespace will be preserved."
echo "============================================"
read -rp "Are you sure? (yes/no): " confirm
if [[ "$confirm" != "yes" ]]; then
  echo "Aborted."
  exit 0
fi

# shellcheck source=/dev/null
source "$ENV_CONFIG"

cd "$PROJECT_ROOT"

echo "[*] Running teardown playbook..."
ansible-playbook playbooks/teardown.yml \
  -i "inventories/$DEPLOY_ENV/hosts.yml" \
  --extra-vars "@configs/$DEPLOY_ENV.yaml" \
  -v

echo "============================================"
echo " Teardown complete — $DEPLOY_ENV"
echo "============================================"
