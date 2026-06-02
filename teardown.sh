#!/usr/bin/env bash
# Tears down the resource group created by deploy-all.sh.
set -euo pipefail
RESOURCE_GROUP_NAME="${RESOURCE_GROUP_NAME:-playground-kamil-ai-sampling}"
read -r -p "Delete resource group '${RESOURCE_GROUP_NAME}'? [y/N] " ans
case "${ans:-N}" in
  y|Y|yes|YES) az group delete --name "${RESOURCE_GROUP_NAME}" --yes --no-wait ;;
  *) echo "aborted" ;;
esac
