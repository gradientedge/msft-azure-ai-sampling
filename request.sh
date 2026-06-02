#!/usr/bin/env bash
# Hits the get-order entry and prints status, traceparent, and timing.
set -euo pipefail
ENTRY_URL="${ENTRY_URL:?set ENTRY_URL=https://<prefix>-get-order.azurewebsites.net}"
ORDER_ID="${ORDER_ID:-test-$(date +%s)}"

uri="${ENTRY_URL}/api/order/${ORDER_ID}"
echo "GET ${uri}"
curl -s -D - -o /tmp/ai-sampling-body.json \
  -w "\nrequest_time: %{time_total}s\n" "${uri}" \
  | awk -v IGNORECASE=1 'BEGIN{print "--- response ---"} /^(HTTP|traceparent|request_time):/ {print}'
echo "--- body ---"
cat /tmp/ai-sampling-body.json
echo
