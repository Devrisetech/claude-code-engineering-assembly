#!/bin/bash

# ============================================================================
# ensure-submodules.sh - make this superproject's submodules ready to work in
#
# Guarantees, for every TOP-LEVEL submodule listed in .gitmodules:
#   1. it is populated (cloned + checked out) ONE LEVEL by default - nested
#      submodules are left alone, not initialized - unless
#      GIT_PLUGIN_SUBMODULE_INIT_RECURSIVE is set to `1` or `true`, in which
#      case every not-yet-populated submodule beneath it is populated too
#      Population is bounded: one shared time budget
#      (GIT_PLUGIN_SUBMODULE_INIT_BUDGET, default 240s) for the whole run, a
#      `--depth 1` for a submodule declared `shallow = true`, and removal of
#      whatever a failed or timed-out clone left behind.
#   2. it sits on a local branch whose name matches the superproject's branch,
#      instead of the detached HEAD `git submodule update` leaves behind
#   3. that branch is reconciled with the commit the superproject currently records
#      for that submodule (the gitlink in superproject's HEAD)
#
# Step 3 is fast-forward ONLY: it brings the gitlink commits in when the branch
# has none of its own, and leaves the branch as is otherwise. Never destroys
# anything, and always exits 0.
#
# The commit to sync to is always the gitlink the superproject currently records
# for this submodule (`git rev-parse "HEAD:<path>"`), which is set by the
# superproject's own sync step before this script runs. If the gitlink commit is
# not yet in the submodule's local object store, it is fetched on demand.
#
# A branch that has to be CREATED always starts at the submodule's own HEAD as
# it stands once populated - the commit genuinely checked out there.
#
# For a submodule this run just populated that IS the commit the superproject
# records, because `git submodule update` checks the gitlink out. The two only
# differ for a submodule that was already populated somewhere else - ahead of
# the gitlink, or on a branch of its own - and there, branching from HEAD is
# what keeps this script from moving the tree out from under whoever put it
# there. Branching from the gitlink instead would silently strand that work on
# a commit nobody is standing on.
#
# Only TOP-LEVEL submodules get a branch, or a sync - whether or not
# GIT_PLUGIN_SUBMODULE_INIT_RECURSIVE is set. A nested submodule is left on its
# gitlink (detached): it is a vendored third-party tree, and creating a branch
# named after your feature inside somebody else's repo helps no one. The
# recursive flag only widens step 1 (population); it never touches steps 2-3.
#
# Nothing here is destructive:
#   - `git submodule update` is only run over a submodule - top-level or
#     nested - that is not populated yet, where there is no local work to
#     rewind. A populated one is left exactly as it stands, and (when
#     recursive) simply walked into to reach what lies beneath it.
#   - `git checkout -B` is never used, so a submodule branch that already
#     carries local commits is never moved by the attach step.
#   - the reconcile is fast-forward only, so a submodule branch with commits of
#     its own is never rewritten or merged into.
#   - any git failure becomes a warning naming the manual command to run, and
#     the script still succeeds.
#
# Runs against the WORKTREE it is invoked from (`git rev-parse --show-toplevel`
# from the starting directory), which is what a worktree session should sync;
# in a plain checkout that is simply the repository itself.
#
# Output: plain text on stdout, empty when there was nothing to do.
# Dependencies: git.
# ============================================================================

# -E propagates the ERR trap into functions, so an unexpected failure inside
# one still reaches on_error instead of exiting silently.
set -Eeuo pipefail

readonly SCRIPT_NAME="$(basename "$0")"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=lib/git-common.sh
source "$SCRIPT_DIR/lib/git-common.sh"

START_DIR="$PWD"
REPO_ROOT=""
BRANCH=""
# Seconds allowed for populating submodules (submodule_budget), and the
# $SECONDS value at which that runs out (0 = no limit).
BUDGET=0
DEADLINE=0

usage() {
    cat <<EOF
Usage: $SCRIPT_NAME [-C <dir>]

Populates every top-level submodule one level deep (nested submodules too,
when GIT_PLUGIN_SUBMODULE_INIT_RECURSIVE is \`1\` or \`true\`), attaches each
top-level submodule to a branch named after the superproject's current
branch, and fast-forwards that branch to the commit the superproject records
for it (the gitlink; merge only, never destructive). Warns and succeeds when
it cannot. Prints nothing when everything is already correct.

Options:
  -C <dir>   Start from <dir> instead of the current directory
  -h, --help Show this help
EOF
}

# Print the report and stop. Always a success: a hook that fails would cost the
# user a session, and no submodule problem is worth that.
finish() {
    render_report
    exit 0
}

on_error() {
    local code=$?
    trap - ERR

    # `set -E` propagates this trap into command-substitution subshells too.
    # Reporting from there would splice the warning into the value the caller
    # is capturing - e.g. BRANCH="$(...)" would come back holding a warning.
    # Inside a subshell, just fail; the parent decides what the failure means.
    #
    # BASH_SUBSHELL, not BASHPID: bash 3.2 - still /bin/bash on macOS - has no
    # BASHPID, so reading it under `set -u` killed this handler with an
    # "unbound variable" error on exactly the paths it exists to keep quiet.
    if [[ "${BASH_SUBSHELL:-0}" -ne 0 ]]; then
        exit "$code"
    fi

    add_warning "$SCRIPT_NAME failed unexpectedly (exit $code at line ${BASH_LINENO[0]:-?})"
    finish
}

trap on_error ERR

# Resolve the tree to work in and the branch every submodule should mirror.
# Returns non-zero when there is nothing to do at all.
resolve_context() {
    local start="$1" main_repo

    REPO_ROOT="$(git -C "$start" rev-parse --show-toplevel 2>/dev/null || true)"
    [[ -n "$REPO_ROOT" ]] || return 1

    # Rule one, same as git-sync.sh: no remote means this plugin stays out of
    # the way. Cloning submodules needs the network anyway.
    main_repo="$(resolve_main_repo "$start")" || return 1
    first_remote "$main_repo" >/dev/null || return 1

    [[ -f "$REPO_ROOT/.gitmodules" ]] || return 1

    BRANCH="$(git -C "$REPO_ROOT" symbolic-ref --short -q HEAD || true)"
    if [[ -z "$BRANCH" ]]; then
        add_warning "the superproject is on a detached HEAD; submodules will be populated but not attached to a branch"
    fi
}

# Initialize one submodule: `git submodule update --init` inside $repo, bounded
# by what is left of the run's budget (see submodule_budget).
#
# Two guards against the failure this exists to prevent - a clone that outlives
# the hook's kill timeout and leaves a half-populated submodule that every later
# session then mistakes for a populated one:
#   - `--depth 1` for a submodule declared `shallow = true`. git honors that key
#     for the initial clone only; the follow-up fetch of the commit the
#     superproject pins is otherwise full-history, which for a large vendored
#     tree is gigabytes.
#   - whatever this call created is removed again when it fails or times out, so
#     the next session starts clean instead of finding a `.git` file and skipping.
#
# $1 repo holding the submodule, $2 its name, $3 its path under $repo, $4 its
# path relative to the superproject (for messages). Returns non-zero on failure.
init_submodule() {
    local repo="$1" name="$2" path="$3" rel="$4"
    local sub="$repo/$path" moddir remaining=0 status=0
    local gitdir_new=0 tree_empty=0 depth_flag=""
    local -a cmd=(git -C "$repo" submodule update --init)

    if submodule_is_shallow "$repo" "$name"; then
        cmd+=(--depth 1)
        depth_flag="--depth 1 "
    fi
    cmd+=(-- "$path")
    local manual
    manual="git -C $(printf '%q' "$repo") submodule update --init ${depth_flag}-- $(printf '%q' "$path")"

    if [[ "$DEADLINE" -gt 0 ]]; then
        remaining=$((DEADLINE - SECONDS))
        if [[ "$remaining" -le 0 ]]; then
            add_warning "skipped $rel: the ${BUDGET}s submodule budget is spent; run: $manual"
            return 1
        fi
    fi

    # Snapshot what exists now, so a failure removes only what this call made.
    moddir="$(cd "$repo" && git rev-parse --git-path "modules/$name" 2>/dev/null || true)"
    if [[ -n "$moddir" && "$moddir" != /* ]]; then
        moddir="$repo/$moddir"
    fi
    if [[ -n "$moddir" && ! -e "$moddir" ]]; then
        gitdir_new=1
    fi
    if [[ ! -e "$sub" ]] || [[ -z "$(ls -A "$sub" 2>/dev/null)" ]]; then
        tree_empty=1
    fi

    run_capture run_bounded "$remaining" "${cmd[@]}" || status=$?
    if [[ "$status" -eq 0 ]]; then
        add_note "initialized $rel"
        return 0
    fi

    if [[ "$gitdir_new" -eq 1 && -n "$moddir" ]]; then
        rm -rf "$moddir"
    fi
    if [[ "$tree_empty" -eq 1 && -d "$sub" ]]; then
        find "$sub" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
    fi

    if [[ "$status" -eq 124 || "$status" -eq 137 ]]; then
        add_warning "could not initialize $rel within ${BUDGET}s (timed out; partial clone removed); run: $manual"
    else
        add_warning "could not initialize $rel ($(capture_reason)); run: $manual"
    fi
    return 1
}

# Populate a top-level submodule. One level only: nested submodules are left
# alone here (they are vendored third-party trees, not this project's
# concern) - unless the caller follows up with populate_nested, below.
ensure_populated() {
    local name="$1" path="$2"

    if [[ -e "$REPO_ROOT/$path/.git" ]]; then
        # Already populated: never run `submodule update` over it, that would
        # rewind any local work to the gitlink. And do not descend into nested
        # submodules - the sync is one level deep.
        return 0
    fi

    init_submodule "$REPO_ROOT" "$name" "$path" "$path"
}

# Attach a populated submodule to $BRANCH, creating that branch where the
# submodule already stands when it does not exist yet.
ensure_branch() {
    local path="$1" sub="$REPO_ROOT/$path" current head
    local -a cmd
    local what

    current="$(git -C "$sub" symbolic-ref --short -q HEAD || true)"
    if [[ "$current" == "$BRANCH" ]]; then
        return 0
    fi

    if git -C "$sub" show-ref --verify --quiet "refs/heads/$BRANCH"; then
        # The branch already exists and may carry local commits; moving it
        # would throw those away, so only check it out.
        cmd=(checkout "$BRANCH")
        what="switched $path to existing branch $BRANCH"
    else
        # `checkout -b` with no start point branches from HEAD - the commit
        # this submodule is actually on. Naming a start point instead is what
        # would move the tree; not naming one is the whole guarantee here.
        head="$(git -C "$sub" rev-parse --short HEAD 2>/dev/null || true)"
        cmd=(checkout -b "$BRANCH")
        what="created branch $BRANCH in $path at ${head:-HEAD}"
    fi

    if run_capture git -C "$sub" "${cmd[@]}"; then
        add_note "$what"
        return 0
    fi

    # %q-quote each argument so the suggested command is copy-pasteable even
    # when $BRANCH contains a space or another shell-special character.
    local cmd_display
    cmd_display="$(printf '%q ' "${cmd[@]}")"
    add_warning "could not attach $path to $BRANCH ($(capture_reason)); run: git -C '$sub' ${cmd_display% }"
    return 1
}

# Reconcile a populated, attached submodule with the commit the superproject records.
#
# The target is always the gitlink in the superproject's current HEAD for this
# submodule path. The submodule's own remote is only contacted when the gitlink
# commit is not yet in the local object store.
sync_submodule() {
    local path="$1" sub="$REPO_ROOT/$path"
    local gitlink_sha head_sha behind remote

    gitlink_sha="$(git -C "$REPO_ROOT" rev-parse "HEAD:$path" 2>/dev/null || true)"
    if [[ -z "$gitlink_sha" ]]; then
        add_warning "cannot read gitlink for $path from superproject HEAD"
        return 0
    fi

    head_sha="$(git -C "$sub" rev-parse HEAD 2>/dev/null || true)"
    [[ -n "$head_sha" ]] || return 0

    # Fetch only when the gitlink commit is not already in the local object store.
    if ! git -C "$sub" cat-file -e "$gitlink_sha" 2>/dev/null; then
        remote="$(first_remote "$sub")" || {
            add_warning "gitlink ${gitlink_sha:0:7} for $path is not in the local store and the submodule has no remote"
            return 0
        }
        if ! run_capture git -C "$sub" fetch --quiet "$remote"; then
            add_warning "could not fetch $remote in $path to retrieve gitlink ${gitlink_sha:0:7} ($(capture_reason))"
            return 0
        fi
        if ! git -C "$sub" cat-file -e "$gitlink_sha" 2>/dev/null; then
            add_warning "gitlink ${gitlink_sha:0:7} for $path not found after fetching $remote; check the submodule's remote"
            return 0
        fi
    fi

    # Already at or ahead of the gitlink — nothing to do.
    if git -C "$sub" merge-base --is-ancestor "$gitlink_sha" "$head_sha"; then
        return 0
    fi

    # A shallow submodule (`shallow = true`, populated at --depth 1) has no
    # history to prove ancestry with: the gitlink commit is present but cut off
    # from HEAD at the shallow boundary, so "gitlink is not an ancestor of HEAD"
    # says nothing about local work. Only go on when HEAD is provably behind the
    # gitlink (HEAD is an ancestor of it, e.g. after a fetch that connected the
    # two); otherwise leave the submodule silently - the gitlink commit is in the
    # object store, which is all this step can guarantee here.
    if [[ "$(git -C "$sub" rev-parse --is-shallow-repository 2>/dev/null)" == "true" ]] \
        && ! git -C "$sub" merge-base --is-ancestor "$head_sha" "$gitlink_sha"; then
        return 0
    fi

    behind="$(git -C "$sub" rev-list --count "$head_sha..$gitlink_sha" 2>/dev/null || echo "?")"

    if tree_is_dirty "$sub"; then
        add_warning "$path is $behind commit(s) behind the superproject gitlink but has uncommitted changes; not fast-forwarding"
        return 0
    fi

    # Fast-forward only, matching the superproject procedure: bring the gitlink
    # commits in when the branch has none of its own, and leave it as is
    # otherwise ("ignore if it can't").
    if run_capture git -C "$sub" merge --ff-only "$gitlink_sha"; then
        add_note "fast-forwarded $path to superproject gitlink (${gitlink_sha:0:7}); it was $behind commit(s) behind"
        return 0
    fi

    add_note "$path has local commits and cannot be fast-forwarded to the superproject gitlink (${gitlink_sha:0:7}); leaving it as is"
}

# Populate every submodule beneath $1 (an absolute path to an already-populated
# submodule worktree), as deep as .gitmodules goes. Only called when
# submodule_init_recursive is on.
#
# An already-populated nested submodule is never touched - same rule as
# ensure_populated - but IS descended into, so a not-yet-populated submodule
# several levels down is still reached without rewinding anything above it.
# None of this grants a branch or a gitlink sync: that stays top-level only
# (see the file header), so every nested submodule is left on the detached
# HEAD `git submodule update` checks it out to.
populate_nested() {
    local repo="$1" name path sub rel

    while IFS=$'\t' read -r name path; do
        [[ -n "$path" ]] || continue
        sub="$repo/$path"
        rel="${sub#"$REPO_ROOT"/}"

        if [[ -e "$sub/.git" ]]; then
            populate_nested "$sub"
            continue
        fi

        if init_submodule "$repo" "$name" "$path" "$rel"; then
            populate_nested "$sub"
        fi
    done < <(submodule_entries "$repo")
}

main() {
    local name path

    if ! resolve_context "$START_DIR"; then
        finish
    fi

    # One budget for the whole run, not per submodule: see submodule_budget.
    BUDGET="$(submodule_budget)"
    if [[ "$BUDGET" -gt 0 ]]; then
        if have_timeout_tool; then
            DEADLINE=$((SECONDS + BUDGET))
        else
            add_warning "neither timeout nor gtimeout is installed; the ${BUDGET}s submodule budget is not enforced (install GNU coreutils)"
        fi
    fi

    while IFS=$'\t' read -r name path; do
        [[ -n "$path" ]] || continue
        if ensure_populated "$name" "$path"; then
            if [[ -n "$BRANCH" ]] && ensure_branch "$path"; then
                sync_submodule "$path"
            fi
            # Deliberately NOT gated on the branch/sync outcome above: nested
            # population is an independent guarantee (step 1) from the
            # branch/gitlink guarantees (steps 2-3), which only ever apply to
            # the top-level submodule itself. A detached superproject HEAD, or
            # a branch checkout that could not be attached, is no reason to
            # also leave nested submodules unpopulated.
            if submodule_init_recursive; then
                populate_nested "$REPO_ROOT/$path"
            fi
        fi
    done < <(submodule_entries "$REPO_ROOT")

    finish
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -C)
            START_DIR="${2:-}"
            if [[ -z "$START_DIR" || ! -d "$START_DIR" ]]; then
                echo "$SCRIPT_NAME: -C needs an existing directory" >&2
                exit 1
            fi
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

main
