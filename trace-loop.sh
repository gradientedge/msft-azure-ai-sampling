#!/usr/bin/env bash
# Continuously call the entry endpoint and append the returned traceparent to a file.
# Usage:
#   ENTRY_URL=https://ai-sampling-<sfx>-get-order.azurewebsites.net ./trace-loop.sh
# Optional env:
#   COUNT=100            number of requests (default: infinite until Ctrl-C)
#   DELAY=1              seconds between requests (default: 1)
#   OUT=traceparents-<ts>.log output file (default: traceparents-<UTC-timestamp>.log)
#   ORDER_ID_PREFIX=test order id prefix; an iteration counter is appended
set -uo pipefail

ENTRY_URL=${ENTRY_URL:-}
if [[ -z "${ENTRY_URL}" ]]; then
  echo "ENTRY_URL is required, e.g. https://ai-sampling-xxxx-get-order.azurewebsites.net" >&2
  exit 1
fi

DELAY=${DELAY:-1}
COUNT=${COUNT:-0}
OUT=${OUT:-traceparents-$(date -u +%Y%m%dT%H%M%SZ).log}
ORDER_ID_PREFIX=${ORDER_ID_PREFIX:-loop}

echo "Writing traceparents to: ${OUT}"
echo "Entry: ${ENTRY_URL}/api/order/{id}"
echo "Delay: ${DELAY}s   Count: ${COUNT:-infinite}"
echo "# iso_timestamp http_code trace_id full_traceparent order_id" >>"${OUT}"

i=0
while :; do
  i=$((i + 1))
  order_id="${ORDER_ID_PREFIX}-$(date +%s)-${i}"
  ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)

  # -D - prints headers to stdout; -o /dev/null discards body
  resp=$(curl -sS -D - -o /dev/null --max-time 60 \
    -H "x-request-id: ${order_id}" \
    -w "HTTP_CODE:%{http_code}" \
    "${ENTRY_URL}/api/order/${order_id}" 2>/dev/null || true)

  code=$(printf '%s' "$resp" | sed -n 's/.*HTTP_CODE:\([0-9]*\)$/\1/p')
  tp=$(printf '%s' "$resp" | awk 'tolower($1)=="traceparent:"{print $2; exit}' | tr -d '\r')
  trace_id=$(printf '%s' "$tp" | awk -F- '{print $2}')

  if [[ -z "${tp}" ]]; then
    line="${ts} ${code:-000} - - ${order_id}"
  else
    line="${ts} ${code} ${trace_id} ${tp} ${order_id}"
  fi
  echo "${line}" | tee -a "${OUT}"

  if [[ "${COUNT}" -gt 0 && "${i}" -ge "${COUNT}" ]]; then
    break
  fi
  sleep "${DELAY}"
done

echo "Done. ${i} requests. Output: ${OUT}"
