# Git Plugin

Repo-wide git housekeeping at session start, for **any** git repository. A session
should not start on stale remote-tracking refs, a detached submodule, or a branch
drifting behind the remote's default. This plugin fixes all three *before the first
prompt*, with no prompting and no configuration.

At `SessionStart` it runs two steps, **in order, in one process**:

1. **Fetch and prune.** Fetch every branch from every remote, pruning each remote's
   own stale branch refs, then fetch tags from the primary remote only (the first
   one configured) and prune stale tag refs against that one remote — tags are a
   single ref space shared by every remote, so pruning them against more than one
   would delete a tag that is local-only, or lives on a different remote, the
   moment any one remote lacking it was fetched.
2. **Attach the worktree.** Fast-forward the branch this tree is on to the remote's
   default branch (`main`, falling back to `master`) using the refs step 1 just
   fetched, then populate, attach, and fast-forward every **top-level** submodule to
   the commit the superproject records for it.

Because the fetch runs before the attach *in the same process*, the attach always
reads freshly-fetched refs — no cross-process coordination is needed.

The hook runs **synchronously** at `SessionStart`, so the agent only starts once it
finishes, whether `claude` opened in the current directory or in a
`claude remote-control --spawn worktree` worktree.

> ### Built for Claude Code Remote Sessions
>
> The attach step exists for projects driven through the **Claude Code Remote Session**
> feature — web, mobile, or any launch where nobody is sitting at a terminal to run
> `git submodule update` first. `claude remote-control --spawn worktree` builds its own
> worktree, cutting `worktree-<name>` from `<remote>/<default>` and leaving submodules
> empty or detached. `SessionStart` runs *inside* the finished worktree and is the
> moment the plugin repairs that. Nothing here is remote-specific, so it works fine
> locally too.

## Guarantees

- **Does nothing outside a git repo**, or in a repo with no remote.
- **Fast-forward only.** A diverged branch (its own commits) is left exactly as is;
  nothing is ever merged, rebased, or forced. A dirty tree is reported, never moved.
- **Attach acts only when the root repo is attached** (on a branch). On a detached
  HEAD the attach step is a silent no-op.
- **Never fails a session.** Every git failure becomes a recorded `Warning: ...`, not
  a failed launch. The hook always exits 0.

## Requirements

> [!WARNING]
> **Linux and macOS only.** The `SessionStart` hook and the bundled skills run Bash scripts. Windows is not supported.

- `git`
- `bash` 3.2 or newer — the macOS system `/bin/bash` qualifies
- `jq` — optional. Without it the hook falls back to plain-text output and a `sed`-based
  payload parse, so nothing breaks.
- `timeout` (GNU coreutils) or `gtimeout` — optional. Without either, the
  [submodule population budget](#submodule-population-budget) is not enforced.

The bundled `recap` skill additionally uses `gh` for its pull-request section (optional).

## Installation

```
/plugin marketplace add Devrisetech/claude-code-engineering-assembly
/plugin install git@engineering-assembly
```

No settings, no `.local.md`, nothing to configure.

## What runs, and when

| Event | Script | Timeout | What it does |
|---|---|---|---|
| `SessionStart` (`startup`, `resume`) | `session-start.sh` | 300s | Fetches + prunes, then attaches the branch the session opened on and its submodules |

Every run is fast-forward only, and every run exits 0. The 300s (5-minute) timeout
is a backstop, not the budget: a killed hook is not retried and can leave a half-cloned
submodule behind, so the one slow operation the hook can reach, populating submodules,
stops itself first. It shares a [240s budget](#submodule-population-budget) across all
submodules, which leaves room for the fetch step inside the 300s.

### Turning steps off

Each step has its own off switch. Set either to any **non-empty** value (including `0`)
to turn that step into a no-op; unset/empty means enabled (the default):

| Variable | Effect |
|---|---|
| `GIT_PLUGIN_GIT_FETCH_DISABLED` | Skip the fetch step; the attach step still runs against whatever remote-tracking refs already exist locally. |
| `GIT_PLUGIN_WORKTREE_ATTACHED_MODE_DISABLED` | Skip the attach step; the fetch/prune still runs. |

Set both to disable the plugin entirely.

### Submodule population budget

Populating a not-yet-populated submodule is a network clone, and a fresh worktree has
none of its submodules yet. One shared time budget bounds all of them:

| Variable | Effect |
|---|---|
| `GIT_PLUGIN_SUBMODULE_INIT_BUDGET` | Seconds allowed for populating every submodule in one run. Default `240`, capped at `270` (the hook itself is killed at 300s); `0` removes the limit. A value that is not a whole number of at most 6 digits is ignored. |

A submodule whose clone outlives the budget is killed (with the git processes it
started), the partial clone it left is removed so the next session retries from a clean
state, and the run reports `could not initialize <path> within <N>s` with the command to
run by hand. Submodules after it are skipped with the same hand-run command instead of
being started. The budget needs `timeout` (GNU coreutils) or `gtimeout`; without either,
population runs unbounded, and the run says so in a warning.

### Recursive submodule init

Submodule population is **top-level only by default**: nested submodules are left alone.
Set `GIT_PLUGIN_SUBMODULE_INIT_RECURSIVE` to `1` or `true` (case-insensitive) to also
populate every nested submodule beneath them, as deep as `.gitmodules` goes. This is an
opt-**in** switch, the inverse of the off switches above: any other value — unset, empty,
`0`, `false` — leaves it off.

Recursion only widens *population*. A nested submodule still gets no branch and no
gitlink sync — it is left on the detached HEAD `git submodule update` checks it out to,
same as a top-level submodule's own nested submodules always were. An already-populated
nested submodule is never re-checked-out; it is only walked into, so a not-yet-populated
submodule further down is still reached without rewinding anything above it.

### Rule zero: stay out of the way

Nothing is synced, and **nothing is printed**, when the project is not inside a git
repository, or is inside one that has **no remote**. The attach step additionally does
nothing on a **detached HEAD** (there is no branch to attach or reconcile).

### Fetch — step 1

Two commands on the main checkout's object store: `git fetch --all --prune` brings
every branch from every remote level with the remote, pruning each remote's own
stale branch refs; `git fetch <remote> --tags --prune --prune-tags`, against the
primary remote only, brings tags level with that remote and prunes stale tag refs.
Tags are run separately, and against only one remote, because `refs/tags/*` is a
single ref space shared by every remote — pruning it against more than one remote
in the same pass would delete a tag the moment any one remote lacking it was
fetched, even a tag the primary remote still has. Either command's failure is
reported; the other still runs.

### Attach — `git-sync.sh`

Fast-forwards **the branch the tree is standing on** to `<remote>/<default>` using the
local remote-tracking refs (no fetch of its own — step 1 did that), then hands the
submodules to `ensure-submodules.sh`.

- **Remote**: the first one `git remote` lists (`origin` in any ordinary clone).
- **Default branch**: `main`, falling back to `master`, read from the local
  `refs/remotes/<remote>/*`.
- **Scope**: whatever branch is checked out where the session opened — the default
  branch itself, a session `worktree-*` branch, or a feature branch you named.
- **Behind the remote, clean** → fast-forward. **Diverged** → left exactly as is.
  **Dirty tree** → skipped and reported. **Detached HEAD** → silent no-op.

**A submodule ahead of its gitlink is not a dirty superproject.** Every dirty check
ignores submodule state (`--ignore-submodules=all`) and asks each submodule directly.

### Submodules — `ensure-submodules.sh`

Runs against the tree the session actually opened in.

1. **Populate** every top-level submodule, **one level deep** by default — nested
   submodules are left alone — or recursively when
   `GIT_PLUGIN_SUBMODULE_INIT_RECURSIVE` is set (see
   [Recursive submodule init](#recursive-submodule-init)).
2. **Attach** each top-level submodule to a local branch **named after the
   superproject's branch**, replacing the detached HEAD `git submodule update` leaves
   behind. A branch that has to be created starts where the submodule already stands; an
   existing branch of that name is checked out, never moved.
3. **Fast-forward** that branch to the commit the superproject records for the submodule
   (the gitlink). If it can't fast-forward, it is left as is.

A submodule declared `shallow = true` in `.gitmodules` is populated at `--depth 1`. git
applies that key to the initial clone only; the follow-up fetch of the commit the
superproject pins is otherwise full-history, which for a large vendored tree is gigabytes.
The pinned commit is therefore present but cut off from the branch tip, so for a shallow
submodule the gitlink step only fast-forwards when the submodule is provably behind the
gitlink; otherwise it is left as is, without a note, rather than reported as local commits.

Nothing here is destructive: `git submodule update` runs only over a not-yet-populated
submodule, `git checkout -B` is never used, and the reconcile is fast-forward only. The
one removal is the cleanup above, which deletes only what that failed run itself created.

### The attached-mode summary

When the attach step runs (the repo was attached), the hook injects **one** short line
into the agent's context: that the repository and each top-level submodule are in
attached mode for new commits. Nothing is injected on a no-op or when the attach step
is disabled.

## Launch status

Only the **latest** status is kept, per session, under the OS temp directory
(`${TMPDIR:-/tmp}/claude-git/<session-id>/git.status`). It combines the fetch/prune
result and the attach report, and is not shown to the agent. To read it yourself:

```
/git:launch-status
```

It also prints the current refs, read live with no fetch: the superproject's attached
branch and commit id, the commit id of `<remote>/main` (falling back to
`<remote>/master`, where `<remote>` is the repo's first configured remote), the
commit id of the local `main` (falling back to `master`), and each top-level
submodule's attached branch and commit id. `scripts/collect-refs.sh` produces this block.

## The `recap` skill

`/git:recap` reports, for the superproject and each top-level submodule, the current
branch and tracking remote (each with its commit id), the working-tree state, and the
matching pull requests — each repo's pull requests are looked up from inside that
repo, so a submodule's PRs are never the superproject's. It then writes a short recap
of the current conversation (asked / done / in flight / blocked) from session context.
It only reports — it never fetches (unless `RECAP_FETCH=1`), pushes, pulls, or commits.
The pull-request section needs `gh` on `PATH` and authenticated; everything else works
without it.

## Running the scripts directly

```bash
bash hooks/git-sync.sh -C /path/to/repo
bash hooks/ensure-submodules.sh -C /path/to/worktree
```

## Layout

```
git/
├── hooks/
│   ├── hooks.json              # SessionStart only
│   ├── session-start.sh        # entry: fetch + prune, then attach, persist status, one summary line
│   ├── git-sync.sh             # worker: fast-forward the current branch, then chain the submodules
│   ├── ensure-submodules.sh    # worker: populate (one level, or recursive) + attach + fast-forward submodules
│   └── lib/git-common.sh       # shared helpers (repo/remote resolution, status, reporting)
└── skills/
    ├── launch-status/
    │   ├── SKILL.md            # read-only: current refs + this session's latest fetch + attach status
    │   └── scripts/collect-refs.sh
    └── recap/
        ├── SKILL.md
        └── scripts/collect-git-state.sh
```

The test suite lives at the repository root under `tests/git/` (not under the plugin),
so it is not shipped with the installed plugin, which carries only `hooks/` and `skills/`:

```
tests/git/
├── run.sh                      # every test; no arguments, no network
├── lib.sh                      # throwaway-repo scaffolding + assertions
├── test-fetch-prune.sh
├── test-fetch-prune-tags-multiremote.sh
├── test-fetch-before-attach.sh
├── test-fetch-fail.sh
├── test-merge-sync.sh
├── test-submodule-sync.sh
├── test-submodule-recursive.sh
├── test-submodule-shallow.sh
├── test-submodule-budget.sh
├── test-stale-session-branch.sh
├── test-detached-noop.sh
├── test-disable-switch.sh
├── test-launch-status-refs.sh
└── test-recap-submodule-prs.sh
```

```bash
bash tests/git/run.sh
```

Each test builds its own bare "remote" and clones under `$TMPDIR`, runs the real hook
scripts against them, and deletes everything afterwards. Nothing touches your own
repositories and nothing reaches the network.

## Migration from the `git-autosync` plugin

The attach-only sync, the `launch-status` for it, and the `recap` skill used to live in a
separate **`git-autosync`** plugin that waited on a fetch barrier this plugin wrote. They
are now folded in here, so there is one plugin and no barrier. To migrate:

- Enable **`git@engineering-assembly`** (it now does both the fetch and the attach) and
  **remove `git-autosync@engineering-assembly`** — that plugin no longer exists.
- The skills moved: `/git-autosync:launch-status` → `/git:launch-status` (now covering
  fetch *and* attach) and `/git-autosync:recap` → `/git:recap`.
- The off switches were renamed (hard rename, no aliases):
  `GIT_PLUGIN_DISABLE` → `GIT_PLUGIN_GIT_FETCH_DISABLED`, and
  `GIT_AUTOSYNC_DISABLE` → `GIT_PLUGIN_WORKTREE_ATTACHED_MODE_DISABLED`.
