#!/bin/bash

# ============================================================================
# inject-nerdgraph-instruction.sh - SessionStart hook: tell the agent to use
# the New Relic MCP server to inspect and the NerdGraph GraphQL API to change.
#
# Driven by hooks.json on SessionStart (startup|resume|clear|compact): stdout is
# added to the session context. nerdgraph-instruction.md is a template; this
# script fills in the region endpoint, the default account id and a status line
# from the environment.
#
#   NEW_RELIC_REGION      US (default), EU or JP, case-insensitive. Unknown -> US.
#   NEW_RELIC_ACCOUNT_ID  digits only; anything else is treated as unset.
#   NEW_RELIC_API_KEY     only tested for being set. Its value is never read out.
#
# Never fails a session: a missing template is a silent no-op.
# ============================================================================

set -euo pipefail

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly TEMPLATE="$SCRIPT_DIR/nerdgraph-instruction.md"

[[ -f "$TEMPLATE" ]] || exit 0

region="$(printf '%s' "${NEW_RELIC_REGION:-US}" | tr '[:lower:]' '[:upper:]')"
case "$region" in
    EU)
        nerdgraph_url="https://api.eu.newrelic.com/graphql"
        explorer_url="https://one.eu.newrelic.com/nerdgraph-graphiql"
        ;;
    JP)
        nerdgraph_url="https://api.jp.newrelic.com/graphql"
        explorer_url="https://one.jp.newrelic.com/nerdgraph-graphiql"
        ;;
    *)
        nerdgraph_url="https://api.newrelic.com/graphql"
        explorer_url="https://one.newrelic.com/nerdgraph-graphiql"
        ;;
esac

account_id="${NEW_RELIC_ACCOUNT_ID:-}"
if [[ "$account_id" =~ ^[0-9]+$ ]]; then
    :
else
    account_id="not set. Ask the user which account, or list them with the \`list_available_new_relic_accounts\` MCP tool"
fi

status=""
if [[ -z "${NEW_RELIC_API_KEY:-}" ]]; then
    status=$'\nNOT CONFIGURED: `NEW_RELIC_API_KEY` is not set, so neither the MCP server nor NerdGraph can authenticate. Tell the user to set it (see the newrelic plugin README) and restart Claude Code.'
fi

content="$(cat "$TEMPLATE" 2>/dev/null)" || exit 0
content="${content//\{\{NERDGRAPH_URL\}\}/$nerdgraph_url}"
content="${content//\{\{EXPLORER_URL\}\}/$explorer_url}"
content="${content//\{\{ACCOUNT_ID\}\}/$account_id}"
content="${content//\{\{STATUS\}\}/$status}"

printf '%s\n' "$content"
exit 0
