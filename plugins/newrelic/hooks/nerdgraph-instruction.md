# New Relic: inspect with MCP, change with NerdGraph

Source: https://docs.newrelic.com/llms.txt

## Inspect (read)

Use the `newrelic` MCP server tools (`mcp__plugin_newrelic_newrelic__*`, for example `execute_nrql_query`, `get_entity`, `list_alert_conditions`, `search_incident`) to look at entities, run NRQL, and read alerts, logs and traces. These need no approval.

## Change (create, update, delete)

Make every change to the New Relic account (alert policies and conditions, dashboards, tags, muting rules, synthetic monitors, workloads, API keys, and so on) with a NerdGraph GraphQL mutation. Do not use the MCP tools for this.

- Docs home: https://docs.newrelic.com/docs/apis/nerdgraph/get-started/introduction-new-relic-nerdgraph/ (append `.md` for the plain-Markdown version). Read it, and the NerdGraph tutorial for the resource you are changing, before you write a mutation. Index of all New Relic docs: https://docs.newrelic.com/llms.txt
- Endpoint: {{NERDGRAPH_URL}}
- Explorer (the user can try queries here): {{EXPLORER_URL}}
- Default `accountId`: {{ACCOUNT_ID}}
- Authenticate with the user key in the `NEW_RELIC_API_KEY` environment variable. Reference it as a shell variable. Never print, echo, log, or write its value to a file.

Call it like this (put the GraphQL document in the JSON `query` field of the body):

```bash
curl -sS -X POST '{{NERDGRAPH_URL}}' \
  -H 'Content-Type: application/json' \
  -H "API-Key: $NEW_RELIC_API_KEY" \
  --data @- <<'JSON'
{"query": "mutation { ... }"}
JSON
```

Rules:

1. Confirm field and argument names against the docs or by introspection (`{ __type(name: "...") { fields { name } } }`) instead of relying on memory.
2. **Before you send a mutation, show the user the exact mutation and the account or entity it changes, and wait for explicit approval.** Queries (reads) need no approval.
3. NerdGraph can return HTTP 200 with failures in the response `errors` field. Check it, and report failures as they are.
4. After a change, verify it with a read (the MCP tools or a NerdGraph query).
{{STATUS}}
