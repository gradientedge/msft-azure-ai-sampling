#!/usr/bin/env bash
set -euo pipefail

# Per-service deploy: build then publish to Function App named by FUNCTION_NAME env var.
RESOURCE_GROUP_NAME="${RESOURCE_GROUP_NAME:?must be set}"
FUNCTION_NAME="${FUNCTION_NAME:?must be set}"

for bin in az node npm func; do
  command -v "$bin" >/dev/null || { echo "Missing required tool: $bin"; exit 1; }
done

echo "[capture-order] Cleaning and building"
rm -rf dist
if [ -f package-lock.json ]; then
  npm ci --prefer-offline --no-audit --no-fund || npm install --no-audit --no-fund
else
  npm install --no-audit --no-fund
fi
npm run build

echo "[capture-order] Publishing to ${FUNCTION_NAME} in ${RESOURCE_GROUP_NAME}"
pushd dist >/dev/null
func azure functionapp publish "${FUNCTION_NAME}" --javascript
popd >/dev/null
