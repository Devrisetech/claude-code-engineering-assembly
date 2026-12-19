# Claude Code Engineering Assembly

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Claude Code plugin marketplace](https://img.shields.io/badge/Claude%20Code-plugin%20marketplace-d97757.svg)](https://code.claude.com/docs/en/plugin-marketplaces)

A [Claude Code](https://code.claude.com) plugin marketplace of software-engineering workflow plugins, maintained by [Devrise Technology](https://github.com/Devrisetech). It covers QA test automation, git housekeeping at session start, and ready-made MCP server bundles for Context7, Atlassian, New Relic and low-cost web search.

## Table of contents

- [About](#about)
- [Plugins](#plugins)
- [Requirements](#requirements)
- [Installation](#installation)
- [Repository structure](#repository-structure)
- [Development](#development)
- [Contributing](#contributing)
- [Support](#support)
- [Maintainers](#maintainers)
- [License](#license)

## About

Engineering teams lose time on the same few things. They ship without anyone driving the change through the app. They copy Jira ticket content in and results back out by hand. They open a session on stale branches or detached submodules. And they wire the same MCP servers into every project by hand. Each plugin in this marketplace takes one of those problems away, so every engineer on the team starts from the same baseline, installed with one command and kept up to date through the marketplace.

## Plugins

| Plugin | Category | Platforms | What it does |
| --- | --- | --- | --- |
| [implementation](plugins/implementation) | development | Any | Runs manual test cases, smoke and regression checks, and bug reproductions on web or Android (`adb`) through the `automation-expert` agent. |
| [git](plugins/git) | development | **Linux, macOS only** | Fetches, prunes, and fast-forwards the branch, and populates and fast-forwards its top-level submodules (nested ones optionally), at `SessionStart`. Fast-forward only, never fails a session. Adds `launch-status` and `recap` skills. |
| [context7](plugins/context7) | development | Any | Bundles the [Context7](https://context7.com) MCP server for up-to-date, version-specific library documentation. |
| [atlassian-api-token](plugins/atlassian-api-token) | development | **Linux, macOS only** | Bundles the Atlassian Remote MCP Server (Rovo) for Jira, Confluence, Jira Service Management, Bitbucket, and Compass, authenticated with a personal API token (Basic auth). Adds `retrieve-jira-ticket` and `create-jira-ticket-comment` skills. |
| [websearch-plus](plugins/websearch-plus) | development | **Linux, macOS only** | Cuts built-in `WebSearch` cost: bundles two free-plan web-search MCP servers (Tavily, You.com) and injects a `SessionStart` instruction to use them first, one at a time until rate limit or quota, with `WebSearch` as the final fallback. |
| [newrelic](plugins/newrelic) | development | **Linux, macOS only** | Bundles the New Relic remote MCP server for inspecting entities, NRQL, alerts, logs and traces (API key from `NEW_RELIC_*` env vars), and injects a `SessionStart` instruction that routes every change through the NerdGraph GraphQL API, with the docs URL and a confirm-before-mutating rule. |

Each plugin's own README documents its skills, configuration, and requirements.

> [!WARNING]
> **`git`, `atlassian-api-token`, `websearch-plus` and `newrelic` work only on Linux and macOS.** They run Bash scripts: `git`, `websearch-plus` and `newrelic` from their `SessionStart` hooks (`git` also from its skills), `atlassian-api-token` from its Jira skills for attachment transfer. Windows is not supported. The other plugins have no scripts and run wherever Claude Code runs.

> [!IMPORTANT]
> Make sure you trust a plugin before installing or using it. Hooks run shell commands on your machine, and MCP servers receive the credentials you configure. Review each plugin's README for what it runs and which tools it uses.

## Requirements

- [Claude Code](https://code.claude.com/docs/en/overview) with plugin support.
- **Linux or macOS** for `git`, `atlassian-api-token`, `websearch-plus` and `newrelic` (see [Plugins](#plugins)).
- Per-plugin extras:
  - **git**: `git` and `bash` 3.2 or newer. `jq` is optional. `timeout` (GNU coreutils) or `gtimeout` is optional, and needed only to enforce the submodule population budget. `gh` is optional, and only the `recap` skill's pull-request section uses it.
  - **implementation**: `adb` and an emulator or device for Android test runs.
  - **context7**: a Context7 API key in `MCP_CONTEXT7_API_KEY`.
  - **atlassian-api-token**: `base64(email:api_token)` in `MCP_ATLASSIAN_BASE64_ENCODED_EMAIL_AND_API_TOKEN`. The Jira skills' attachment transfer also needs `curl`, `jq`, `MCP_ATLASSIAN_ACCOUNT_USERNAME` and `MCP_ATLASSIAN_ACCOUNT_API_TOKEN`.
  - **websearch-plus**: at least one of `MCP_TAVILY_API_KEY`, `MCP_YOUCOM_API_KEY`. Providers without a key are skipped.
  - **newrelic**: a New Relic user key in `NEW_RELIC_API_KEY`. Optional: `NEW_RELIC_ACCOUNT_ID`, `NEW_RELIC_REGION` (`US`, `EU`, `JP`), `NEW_RELIC_MCP_URL`. `bash` 3.2 or newer, and `curl` for NerdGraph calls.

## Installation

Add the marketplace in a Claude Code session:

```
/plugin marketplace add Devrisetech/claude-code-engineering-assembly
```

Install a plugin by its name and the marketplace name, `engineering-assembly`:

```
/plugin install implementation@engineering-assembly
```

You can also browse and install plugins from the `/plugin` menu. From a shell, the same commands are `claude plugin marketplace add Devrisetech/claude-code-engineering-assembly` and `claude plugin install <plugin>@engineering-assembly`.

## Repository structure

```
claude-code-engineering-assembly/
├── .claude-plugin/
│   └── marketplace.json        # Marketplace index (lists every plugin)
├── .github/                    # Issue/PR templates, workflows
├── plugins/
│   └── <plugin-name>/
│       ├── .claude-plugin/
│       │   └── plugin.json     # Plugin manifest (name, description, version, author, homepage, repository, license)
│       ├── .mcp.json           # MCP server definitions (optional)
│       ├── agents/             # Subagent definitions (optional)
│       ├── hooks/              # Event hooks (optional)
│       ├── skills/             # Skill definitions (optional)
│       └── README.md           # Plugin documentation
└── tests/
    └── <plugin-name>/          # Plugin test suite (optional), kept out of the installed plugin
```

A plugin ships only the components it needs:
- `implementation` provides an agent.
- `git` provides hooks, skills, and a test suite.
- `atlassian-api-token` wraps an MCP server and adds skills.
- `context7` is a thin wrapper around an MCP server.
- `websearch-plus` bundles several MCP servers and a hook that injects usage instructions.
- `newrelic` bundles an MCP server and a hook that injects NerdGraph instructions, with a test suite.

## Development

Validate the marketplace and every plugin manifest:

```bash
claude plugin validate .
```

Run the git plugin's test suite (no network needed):

```bash
bash tests/git/run.sh
```

Run the newrelic plugin's test suite (no network needed):

```bash
bash tests/newrelic/run.sh
```

To try your changes, add your local checkout as a marketplace with `/plugin marketplace add ./` and install from it. [CONTRIBUTING.md](CONTRIBUTING.md) has the full workflow, including the version-bump rule.

## Contributing

Contributions are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request. Everyone taking part in the project is expected to follow the [Code of Conduct](CODE_OF_CONDUCT.md).

Report security vulnerabilities privately as described in [SECURITY.md](SECURITY.md), not in a public issue.

## Support

- **Bugs and feature requests:** [open an issue](https://github.com/Devrisetech/claude-code-engineering-assembly/issues/new/choose).
- **Questions about Claude Code itself:** the [Claude Code documentation](https://code.claude.com/docs).

## Maintainers

Maintained by [Devrise Technology](https://github.com/Devrisetech) — [hello@devrisetech.com](mailto:hello@devrisetech.com).

## License

Released under the [MIT License](LICENSE). The license covers every plugin in this repository.
