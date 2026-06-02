#!/usr/bin/env bash
# Read trace IDs from a traceparents log file and check which ones exist in
# Application Insights. Produce a report with counts, percentage and the lists
# of existing / missing operation IDs.
#
# Usage:
#   ./verify-traces.sh <traceparents-file> [--app-insights NAME] [--rg NAME] \
#                                          [--out report.txt] [--lookback 24h]
#
# Env fallbacks:
#   APP_INSIGHTS_NAME  (default: ai-sampling-52be-ai)
#   RESOURCE_GROUP_NAME (default: playground-kamil-ai-sampling)
#   LOOKBACK            (default: 24h)
set -euo pipefail

FILE=""
APP_INSIGHTS_NAME=${APP_INSIGHTS_NAME:-ai-sampling-52be-ai}
RESOURCE_GROUP_NAME=${RESOURCE_GROUP_NAME:-playground-kamil-ai-sampling}
LOOKBACK=${LOOKBACK:-24h}
OUT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app-insights) APP_INSIGHTS_NAME="$2"; shift 2;;
    --rg)           RESOURCE_GROUP_NAME="$2"; shift 2;;
    --out)          OUT="$2"; shift 2;;
    --lookback)     LOOKBACK="$2"; shift 2;;
    -h|--help)
      sed -n '2,15p' "$0"; exit 0;;
    *)
      if [[ -z "${FILE}" ]]; then FILE="$1"; else echo "unknown arg: $1" >&2; exit 1; fi
      shift;;
  esac
done

if [[ -z "${FILE}" || ! -f "${FILE}" ]]; then
  echo "Usage: $0 <traceparents-file>" >&2
  exit 1
fi

if [[ -z "${OUT}" ]]; then
  base=$(basename "${FILE}" .log)
  OUT="report-${base}.txt"
fi

echo "==> Reading trace IDs from ${FILE}"
# Extract column 3 (trace_id) from successful (HTTP 200) lines, skip header and dashes
TRACE_IDS=$(awk '/^#/ {next} $2==200 && $3 ~ /^[0-9a-f]{32}$/ {print $3}' "${FILE}" | sort -u)
TOTAL=$(printf '%s\n' "${TRACE_IDS}" | sed '/^$/d' | wc -l | tr -d ' ')

if [[ "${TOTAL}" -eq 0 ]]; then
  echo "no trace IDs found in ${FILE}" >&2
  exit 1
fi
echo "==> ${TOTAL} unique trace IDs to verify"

echo "==> Resolving Application Insights app id (${APP_INSIGHTS_NAME})"
AI_ID=$(az monitor app-insights component show \
  -g "${RESOURCE_GROUP_NAME}" --app "${APP_INSIGHTS_NAME}" \
  --query appId -o tsv)

# Build KQL list of quoted IDs. KQL `in` accepts up to ~10k values.
QUOTED=$(printf "'%s'," ${TRACE_IDS} | sed 's/,$//')

echo "==> Querying App Insights (lookback ${LOOKBACK})"
TMP=$(mktemp)
az monitor app-insights query --app "${AI_ID}" --analytics-query \
  "union requests, dependencies, traces
   | where timestamp > ago(${LOOKBACK})
   | where operation_Id in (${QUOTED})
   | summarize spans=count(), roles=dcount(cloud_RoleName), role_set=make_set(cloud_RoleName)
       by operation_Id" \
  -o json > "${TMP}"

# Parse: produce two newline-separated lists — found IDs and missing IDs.
FOUND=$(python3 - "${TMP}" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    data = json.load(f)
rows = data["tables"][0]["rows"] if data.get("tables") else []
cols = [c["name"] for c in data["tables"][0]["columns"]] if data.get("tables") else []
i_op = cols.index("operation_Id")
i_spans = cols.index("spans")
i_roles = cols.index("roles")
i_set = cols.index("role_set")
for r in rows:
    rs = r[i_set]
    if isinstance(rs, list):
        rs = ",".join(sorted(rs))
    print(f"{r[i_op]}\t{r[i_spans]}\t{r[i_roles]}\t{rs}")
PY
)

# Determine missing
FOUND_IDS=$(printf '%s\n' "${FOUND}" | awk -F'\t' 'NF>=1 {print $1}' | sed '/^$/d' | sort -u)
MISSING_IDS=$(comm -23 <(printf '%s\n' "${TRACE_IDS}") <(printf '%s\n' "${FOUND_IDS}"))

FOUND_COUNT=$(printf '%s\n' "${FOUND_IDS}" | sed '/^$/d' | wc -l | tr -d ' ')
MISSING_COUNT=$((TOTAL - FOUND_COUNT))
PCT=$(python3 -c "print(f'{${FOUND_COUNT}*100/${TOTAL}:.2f}')")

EXPECTED_ROLES=5
FULL=$(printf '%s\n' "${FOUND}" | awk -F'\t' -v n=${EXPECTED_ROLES} '$3==n' | wc -l | tr -d ' ')
PARTIAL=$(printf '%s\n' "${FOUND}" | awk -F'\t' -v n=${EXPECTED_ROLES} 'NF>=3 && $3<n' | wc -l | tr -d ' ')

{
  echo "Application Insights trace verification report"
  echo "=============================================="
  echo "Source file:         ${FILE}"
  echo "App Insights:        ${APP_INSIGHTS_NAME}  (id=${AI_ID})"
  echo "Resource group:      ${RESOURCE_GROUP_NAME}"
  echo "Lookback:            ${LOOKBACK}"
  echo "Generated:           $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo
  echo "Total unique trace IDs:  ${TOTAL}"
  echo "Found in App Insights:   ${FOUND_COUNT}  (${PCT}%)"
  echo "Missing:                 ${MISSING_COUNT}"
  echo
  echo "Roles present (expected ${EXPECTED_ROLES}):"
  echo "  All ${EXPECTED_ROLES} roles:  ${FULL}"
  echo "  Partial (<${EXPECTED_ROLES}): ${PARTIAL}"
  echo
  echo "----- EXISTING (operation_Id  spans  roles  role_set) -----"
  if [[ -n "${FOUND}" ]]; then
    printf '%s\n' "${FOUND}" | column -t -s $'\t'
  else
    echo "(none)"
  fi
  echo
  echo "----- MISSING operation_Ids -----"
  if [[ -n "${MISSING_IDS}" ]]; then
    printf '%s\n' "${MISSING_IDS}"
  else
    echo "(none)"
  fi
} | tee "${OUT}"

rm -f "${TMP}"
echo
echo "Report written to: ${OUT}"
