#!/usr/bin/env bash
# Lab 3, step 2: x-ray admin MCP calls over Streamable HTTP with curl.
#
#   kubectl --context admin@homelab -n xray-graph port-forward svc/xray-graph 8080:80
#   export XRAY_ADMIN_TOKEN=...            # from the log, step 1
#   ./xray-admin.sh list                   # admin tools and their arguments
#   ./xray-admin.sh call tenant_create '{"tenant":"alwayson"}'
#   ./xray-admin.sh schema forget          # one tool in full
#   XRAY_PATH=/mcp/t/alwayson XRAY_TOKEN=... ./xray-admin.sh list   # as an agent, on its tenant
#   ./xray-admin.sh setup                  # tenants + agents for lab 3, tokens to ../.secrets/
#
# XRAY_URL defaults to the port-forward. Agent tokens are shown once by x-ray, so setup
# writes each tool result to ../.secrets/<agent>.json (chmod 600) instead of the terminal.
set -euo pipefail

# XRAY_PATH=/mcp/t/<tenant> with XRAY_TOKEN=<agent token> talks to a tenant instead of admin.
URL="${XRAY_URL:-http://localhost:8080}${XRAY_PATH:-/mcp/admin}"
TOKEN="${XRAY_TOKEN:-${XRAY_ADMIN_TOKEN:-}}"
[ -n "$TOKEN" ] || { echo "export XRAY_ADMIN_TOKEN (or XRAY_TOKEN with XRAY_PATH) first" >&2; exit 1; }
SECRETS="$(cd "$(dirname "$0")/.." && pwd)/.secrets"
HDR=$(mktemp)
trap 'rm -f "$HDR"' EXIT

# POST one JSON-RPC message; print the JSON result (plain JSON or the data: line of SSE).
# Exit on an HTTP error: 401 here means the token is not the admin's (an agent token is not enough).
rpc() {
  local body code
  body=$(curl -sS -D "$HDR" -w '\n%{http_code}' "$URL" \
    -H "Authorization: Bearer $TOKEN" \
    -H 'Content-Type: application/json' \
    -H 'Accept: application/json, text/event-stream' \
    ${SID:+-H "Mcp-Session-Id: $SID"} \
    -d "$1")
  code=${body##*$'\n'}
  if [ "$code" -ge 400 ]; then
    echo "HTTP $code from $URL: ${body%$'\n'*}" >&2
    [ "$code" = 401 ] && echo "XRAY_ADMIN_TOKEN must be the admin token from the x-ray log (step 1)" >&2
    exit 1
  fi
  printf '%s\n' "${body%$'\n'*}" | sed -n 's/^data: //p; /^{/p'
}

init() {
  rpc '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"lab3","version":"0"}}}' >/dev/null
  SID=$(grep -i '^mcp-session-id:' "$HDR" | cut -d' ' -f2 | tr -d '\r' || true)
  rpc '{"jsonrpc":"2.0","method":"notifications/initialized"}' >/dev/null
}

call() { # tool, json args
  rpc "$(jq -nc --arg n "$1" --argjson a "$2" '{jsonrpc:"2.0",id:1,method:"tools/call",params:{name:$n,arguments:$a}}')"
}

init
case "${1:-}" in
  list)
    rpc '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
      | jq -r '.result.tools[] | "\(.name): \(.inputSchema.properties | keys | join(", "))\n    \(.description | split("\n")[0])"'
    ;;
  schema) # full description and input schema of one tool
    rpc '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
      | jq --arg n "$2" '.result.tools[] | select(.name == $n) | {description, inputSchema}'
    ;;
  call)
    call "$2" "${3:-{\}}" | jq .
    ;;
  setup)
    mkdir -p "$SECRETS" && chmod 700 "$SECRETS"
    for t in alwayson lab3-other; do
      echo "tenant_create $t:"; call tenant_create "{\"tenant\":\"$t\"}" | jq -c '.result // .error'
    done
    for pair in alwayson:alwayson other:lab3-other; do
      a=${pair%%:*}; t=${pair#*:}
      call agent_create "{\"agent\":\"$a\",\"tenants\":[\"$t\"]}" > "$SECRETS/$a.json"
      chmod 600 "$SECRETS/$a.json"
      echo "agent_create $a -> $SECRETS/$a.json ($(jq -r 'if .error then "error: "+.error.message elif .result.isError then "tool error" else "ok" end' "$SECRETS/$a.json"))"
      # 2.13: agent_create stores tenants=null despite the argument; without a grant the
      # agent's token gets 401 on /mcp/t/<tenant>.
      echo "agent_grant $a $t:"; call agent_grant "{\"agent\":\"$a\",\"tenant\":\"$t\"}" | jq -c '.result // .error'
    done
    ;;
  *) sed -n '2,12p' "$0"; exit 1 ;;
esac
