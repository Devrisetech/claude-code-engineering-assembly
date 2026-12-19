# newrelic Plugin

Integrates [New Relic](https://newrelic.com) into Claude Code: inspect your account through New Relic's remote MCP server, and make every change through the NerdGraph GraphQL API.

## Overview

The plugin has two parts:

1. **MCP server** (`.mcp.json`): the New Relic remote MCP server, authenticated with a user API key read from an environment variable. It exposes read-oriented tools for entities, NRQL queries, alerts, incidents, logs, errors and traces. See the [tool reference](https://docs.newrelic.com/docs/agentic-ai/mcp/tool-reference/).
2. **SessionStart hook**: injects [`hooks/nerdgraph-instruction.md`](hooks/nerdgraph-instruction.md) into the session context (on `startup`, `resume`, `clear` and `compact`). It tells Claude to:
   - inspect with the MCP tools;
   - make every create, update or delete with a [NerdGraph](https://docs.newrelic.com/docs/apis/nerdgraph/get-started/introduction-new-relic-nerdgraph/) mutation, and read that page (and the tutorial for the resource) before writing one;
   - show you the exact mutation and wait for your approval before sending it;
   - use your region's endpoint and your default account id.

The hook fills in the endpoint, explorer URL and account id from your environment. It tests whether `NEW_RELIC_API_KEY` is set but never reads the value into the context.

## Environment variables

| Variable | Required | Default | Purpose |
| --- | --- | --- | --- |
| `NEW_RELIC_API_KEY` | yes | none | A New Relic **user key** (`NRAK-…`). Used for the MCP server (`api-key` header) and for NerdGraph (`API-Key` header). |
| `NEW_RELIC_ACCOUNT_ID` | recommended | none | Default `accountId` for mutations. Digits only. If unset, Claude asks you which account. |
| `NEW_RELIC_REGION` | no | `US` | `US`, `EU` or `JP` (case-insensitive). Selects the NerdGraph endpoint and explorer URL in the injected instruction. |
| `NEW_RELIC_MCP_URL` | no | `https://mcp.newrelic.com/mcp/` | MCP endpoint. Set it for EU or JP (below). |

| Region | `NEW_RELIC_REGION` | `NEW_RELIC_MCP_URL` | NerdGraph endpoint |
| --- | --- | --- | --- |
| US | `US` (or unset) | unset | `https://api.newrelic.com/graphql` |
| EU | `EU` | `https://mcp.eu.newrelic.com/mcp/` | `https://api.eu.newrelic.com/graphql` |
| JP | `JP` | `https://mcp.jp.newrelic.com/mcp/` | `https://api.jp.newrelic.com/graphql` |

## Configuration

The server is a remote HTTP MCP server. The key is read from the environment at connect time, so no secret is committed:

```json
{
  "mcpServers": {
    "newrelic": {
      "type": "http",
      "url": "${NEW_RELIC_MCP_URL:-https://mcp.newrelic.com/mcp/}",
      "headers": { "api-key": "${NEW_RELIC_API_KEY}" }
    }
  }
}
```

## Setup

1. Check the prerequisites on your New Relic organization ([MCP overview](https://docs.newrelic.com/docs/agentic-ai/mcp/overview/)): a paid plan (the MCP server is not available on Free plans), your group has a role that can use the MCP server, and the feature-control toggles **New Relic MCP Server**, **Local Clients** and **API Keys** are on. **API Keys** is off by default, so an admin usually has to enable it.
2. Create a user key at <https://one.newrelic.com/api-keys> (user menu, **API keys**). See [New Relic API keys](https://docs.newrelic.com/docs/apis/intro-apis/new-relic-api-keys/). Use a user key: license keys and browser keys do not work with NerdGraph.
3. Export the variables in your shell environment (for example in `~/.zshrc`):

   ```sh
   export NEW_RELIC_API_KEY="NRAK-..."
   export NEW_RELIC_ACCOUNT_ID="1234567"
   # EU or JP accounts only:
   export NEW_RELIC_REGION="EU"
   export NEW_RELIC_MCP_URL="https://mcp.eu.newrelic.com/mcp/"
   ```

4. Install the plugin (see below) and restart Claude Code so the variables are in scope.

## Permissions

MCP tools are named `mcp__plugin_newrelic_newrelic__<tool>`. Allow the read-only tools you use to avoid approval prompts, for example:

```json
{
  "permissions": {
    "allow": [
      "mcp__plugin_newrelic_newrelic__execute_nrql_query",
      "mcp__plugin_newrelic_newrelic__get_entity",
      "mcp__plugin_newrelic_newrelic__list_alert_conditions"
    ]
  }
}
```

Do not blanket-allow `curl` to the NerdGraph endpoint: the confirm-before-mutating rule relies on you seeing the request.

## Installation

```
/plugin marketplace add Devrisetech/claude-code-engineering-assembly
/plugin install newrelic@engineering-assembly
```

## Usage

Nothing to invoke. Ask Claude to look at your account ("why is checkout latency up?", "list open incidents") and it uses the MCP tools. Ask it to change something ("add a tag to this entity", "create an alert condition") and it drafts a NerdGraph mutation, shows it to you, and sends it only after you approve. Verify the server is connected with `/mcp`, and the hook with `/hooks`.

To change the rules, edit [`hooks/nerdgraph-instruction.md`](hooks/nerdgraph-instruction.md).

## Limitations

- **API-key auth only.** New Relic recommends OAuth for MCP clients. With an API key, the OAuth-only tools are unavailable: `natural_language_to_nrql_query`, `search_notebooks`, `get_notebook`, `generate_alert_insights_report`, `generate_user_impact_report`, `analyze_deployment_impact`, `analyze_github_newrelic_gaps`, and the preview trace tools. Check the [tool reference](https://docs.newrelic.com/docs/agentic-ai/mcp/tool-reference/) for the current list. To use OAuth instead, add New Relic's server yourself as described in the [setup guide](https://docs.newrelic.com/docs/agentic-ai/mcp/setup/); `NEW_RELIC_API_KEY` is then needed only for NerdGraph.
- The MCP server is rate limited (2,000 tool calls per hour per user, per New Relic's docs), and some tools need an Advanced Compute add-on.
- The "confirm before mutating" rule is an instruction to the model, not an enforced control. Give the user key only the access you are willing to let the agent use. The key is expanded by the shell, so it is visible in the local process list while `curl` runs.

## Requirements

> [!WARNING]
> **Linux and macOS only.** The `SessionStart` hook runs a Bash script. Windows is not supported.

- `bash` 3.2 or newer, and `curl` (used by Claude to call NerdGraph).
- A New Relic user key in `NEW_RELIC_API_KEY`.
- Network access to the New Relic MCP and NerdGraph endpoints.
