#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# install.sh — Deploy K3s cluster for a given environment
# Usage:  ./deployments/install.sh <local-testing|lab-testing|production>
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
echo " K3s IaC — Installing ($DEPLOY_ENV)"
echo "============================================"

# Source environment variables
# shellcheck source=/dev/null
source "$ENV_CONFIG"

cd "$PROJECT_ROOT"

# Install Ansible collections
echo "[*] Installing Ansible collections..."
ansible-galaxy collection install -r requirements.yml --force

# Run main playbook
echo "[*] Running deployment playbook..."
ansible-playbook playbooks/main.yml \
  -i "inventories/$DEPLOY_ENV/hosts.yml" \
  --extra-vars "@configs/$DEPLOY_ENV.yaml" \
  -v

echo "============================================"
echo " Deployment complete — $DEPLOY_ENV"
echo "============================================"
