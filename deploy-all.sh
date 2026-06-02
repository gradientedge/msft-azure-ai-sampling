#!/usr/bin/env bash
# Provisions Azure resources and deploys all 5 ai-sampling chain test services.
#
# Required env (or accept defaults):
#   RESOURCE_GROUP_NAME    default: playground-kamil-ai-sampling
#   LOCATION               default: westeurope
#   PREFIX                 default: ai-sampling-<random-4>
#   APP_INSIGHTS_NAME      default: ${PREFIX}-ai
#   STORAGE_NAME           default: ${PREFIX//-/}stor  (lowercased, no dashes, may be truncated)
#   SB_NAMESPACE           default: ${PREFIX}-sb
#   SB_QUEUE_NAME          default: orders
#   PLAN_NAME              default: ${PREFIX}-plan
#
# Each Function App is named ${PREFIX}-<role>.
set -euo pipefail

RESOURCE_GROUP_NAME="${RESOURCE_GROUP_NAME:-playground-kamil-ai-sampling}"
LOCATION="${LOCATION:-westeurope}"
if [[ -z "${RAND:-}" ]]; then
  RAND=$(printf '%04x' $((RANDOM % 65536)))
fi
PREFIX="${PREFIX:-ai-sampling-${RAND}}"
APP_INSIGHTS_NAME="${APP_INSIGHTS_NAME:-${PREFIX}-ai}"
SB_NAMESPACE="${SB_NAMESPACE:-${PREFIX}-bus}"
SB_QUEUE_NAME="${SB_QUEUE_NAME:-orders}"
PLAN_NAME="${PLAN_NAME:-${PREFIX}-plan}"

# Storage account name: lowercase, alphanumeric, <=24 chars.
DEFAULT_STORAGE="$(echo "${PREFIX}stor" | tr -cd 'a-z0-9' | cut -c1-24)"
STORAGE_NAME="${STORAGE_NAME:-${DEFAULT_STORAGE}}"

SERVICES=(get-order get-product reprice-order capture-order place-order)

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"

for bin in az curl node npm func jq; do
  command -v "$bin" >/dev/null || { echo "Missing required tool: $bin"; exit 1; }
done

echo "==> Resource group ${RESOURCE_GROUP_NAME} in ${LOCATION}"
az group create --name "${RESOURCE_GROUP_NAME}" --location "${LOCATION}" -o none

echo "==> Storage account ${STORAGE_NAME}"
az storage account create \
  --name "${STORAGE_NAME}" \
  --resource-group "${RESOURCE_GROUP_NAME}" \
  --location "${LOCATION}" \
  --sku Standard_LRS -o none

echo "==> Application Insights ${APP_INSIGHTS_NAME}"
az extension add --name application-insights --upgrade -y >/dev/null 2>&1 || true
AI_CONNECTION_STRING=$(az monitor app-insights component create \
  --app "${APP_INSIGHTS_NAME}" \
  --location "${LOCATION}" \
  --resource-group "${RESOURCE_GROUP_NAME}" \
  --query connectionString -o tsv)

echo "==> Service Bus namespace ${SB_NAMESPACE} + queue ${SB_QUEUE_NAME}"
az servicebus namespace create \
  --name "${SB_NAMESPACE}" \
  --resource-group "${RESOURCE_GROUP_NAME}" \
  --location "${LOCATION}" \
  --sku Standard -o none
az servicebus queue create \
  --name "${SB_QUEUE_NAME}" \
  --namespace-name "${SB_NAMESPACE}" \
  --resource-group "${RESOURCE_GROUP_NAME}" -o none
SB_CONNECTION=$(az servicebus namespace authorization-rule keys list \
  --resource-group "${RESOURCE_GROUP_NAME}" \
  --namespace-name "${SB_NAMESPACE}" \
  --name RootManageSharedAccessKey \
  --query primaryConnectionString -o tsv)

echo "==> (Each Function App will auto-create its own Flex Consumption plan)"

# Create 5 Function Apps first (we need their URLs to wire downstream services).
# Each app gets its own Flex Consumption plan (auto-created by --flexconsumption-location).
# That's fine: Flex bills per execution, so plan-count has no cost impact and avoids
# the CLI gymnastics required to share a single Flex plan.
declare -a APP_NAMES=()
declare -a APP_HOSTS=()

poll_property() {
  local app="$1" prop="$2" attempts="${3:-90}" value=""
  for _ in $(seq 1 "${attempts}"); do
    value=$(az functionapp show \
      -g "${RESOURCE_GROUP_NAME}" -n "${app}" \
      --query "${prop}" -o tsv 2>/dev/null || true)
    if [[ -n "${value}" ]]; then
      printf '%s' "${value}"
      return 0
    fi
    sleep 2
  done
  return 1
}

for svc in "${SERVICES[@]}"; do
  app="${PREFIX}-${svc}"
  APP_NAMES+=("${app}")
  echo "==> Function App ${app}"
  az functionapp create \
    --name "${app}" \
    --resource-group "${RESOURCE_GROUP_NAME}" \
    --flexconsumption-location "${LOCATION}" \
    --storage-account "${STORAGE_NAME}" \
    --app-insights "${APP_INSIGHTS_NAME}" \
    --runtime node \
    --runtime-version 22 -o none
done

# Default host name for a Function App is deterministic; no need to query Azure.
for i in "${!APP_NAMES[@]}"; do
  app="${APP_NAMES[$i]}"
  APP_HOSTS+=("https://${app}.azurewebsites.net")
  echo "    ${app} -> ${APP_HOSTS[$i]}"
done

# Index helpers
host_for() {
  case "$1" in
    get-order)     echo "${APP_HOSTS[0]}";;
    get-product)   echo "${APP_HOSTS[1]}";;
    reprice-order) echo "${APP_HOSTS[2]}";;
    capture-order) echo "${APP_HOSTS[3]}";;
    place-order)   echo "${APP_HOSTS[4]}";;
  esac
}

GET_PRODUCT_URL="$(host_for get-product)/api/product"
REPRICE_URL="$(host_for reprice-order)/api/reprice"
CAPTURE_URL="$(host_for capture-order)/api/capture"

NODE_ARGS="--loader=import-in-the-middle/hook.mjs --import ./dist/src/opentelemetry.mjs --enable-source-maps"

set_settings() {
  local app="$1"; shift
  az functionapp config appsettings set \
    --name "${app}" \
    --resource-group "${RESOURCE_GROUP_NAME}" \
    --settings "$@" -o none
}

echo "==> Wiring app settings"
COMMON=(
  "APPLICATIONINSIGHTS_CONNECTION_STRING=${AI_CONNECTION_STRING}"
  "languageWorkers__node__arguments=${NODE_ARGS}"
  "SB_QUEUE_NAME=${SB_QUEUE_NAME}"
)
for svc in "${SERVICES[@]}"; do
  app="${PREFIX}-${svc}"
  case "$svc" in
    get-order)
      set_settings "$app" "${COMMON[@]}" \
        "GET_PRODUCT_URL=${GET_PRODUCT_URL}" \
        "REPRICE_URL=${REPRICE_URL}" \
        "CAPTURE_URL=${CAPTURE_URL}"
      ;;
    capture-order)
      set_settings "$app" "${COMMON[@]}" \
        "SERVICEBUS_CONNECTION=${SB_CONNECTION}"
      ;;
    place-order)
      set_settings "$app" "${COMMON[@]}" \
        "SERVICEBUS_CONNECTION=${SB_CONNECTION}" \
        "REPRICE_URL=${REPRICE_URL}"
      ;;
    *)
      set_settings "$app" "${COMMON[@]}"
      ;;
  esac
done

echo "==> Building and publishing services in parallel"
LOG_DIR="${ROOT_DIR}/.deploy-logs"
mkdir -p "${LOG_DIR}"
declare -a PIDS=()
declare -a JOB_LABELS=()
for svc in "${SERVICES[@]}"; do
  app="${PREFIX}-${svc}"
  log="${LOG_DIR}/${svc}.log"
  echo "    starting ${svc} -> ${log}"
  (
    cd "${ROOT_DIR}/${svc}"
    RESOURCE_GROUP_NAME="${RESOURCE_GROUP_NAME}" FUNCTION_NAME="${app}" ./deploy.sh
  ) >"${log}" 2>&1 &
  PIDS+=("$!")
  JOB_LABELS+=("${svc}")
done

FAILED=0
for i in "${!PIDS[@]}"; do
  pid="${PIDS[$i]}"
  label="${JOB_LABELS[$i]}"
  if wait "${pid}"; then
    echo "    [ok]   ${label}"
  else
    echo "    [FAIL] ${label} (see ${LOG_DIR}/${label}.log)"
    FAILED=1
  fi
done
if [[ "${FAILED}" -ne 0 ]]; then
  echo "ERROR: one or more service deployments failed. See logs in ${LOG_DIR}" >&2
  exit 1
fi

echo
echo "============================================================"
echo "Deployed AI sampling chain. Entry endpoint:"
echo "  $(host_for get-order)/api/order/test-1"
echo
echo "Sample request:"
echo "  curl -i $(host_for get-order)/api/order/test-1"
echo
echo "Capture the returned traceparent's trace-id and query App Insights:"
cat <<KQL
  union requests, dependencies, traces, exceptions
  | where operation_Id == "<TRACE_ID>"
  | summarize spans = count() by cloud_RoleName, itemType
  | order by cloud_RoleName asc
KQL
echo "============================================================"
