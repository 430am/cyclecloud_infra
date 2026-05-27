#!/bin/bash
# Fetch the CycleCloud VM admin SSH private key from Key Vault and drop
# it at ~/.ssh/cyclecloud.pem (mode 600) so it can be used directly with
# `ssh -i ~/.ssh/cyclecloud.pem ccadmin@<vm-ip>`.
set -euo pipefail

cd "$(dirname "$0")/../../terraform"   # so `terraform output` works

KEY_FILE="${HOME}/.ssh/cyclecloud.pem"
mkdir -p "$(dirname "$KEY_FILE")"

az keyvault secret show \
  --vault-name "$(terraform output -raw key_vault_name)" \
  --name "$(terraform output -raw ssh_private_key_secret_name)" \
  --query value -o tsv > "$KEY_FILE"

chmod 600 "$KEY_FILE"
echo "Wrote $KEY_FILE"
