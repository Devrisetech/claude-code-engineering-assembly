#!/bin/bash
# Populating submodules is bounded by one shared time budget
# (GIT_PLUGIN_SUBMODULE_INIT_BUDGET). A clone that hangs is killed with its
# children, its partial state is removed, the run still exits 0 with a warning
# naming the command to run by hand, and the submodules after it are skipped
# rather than started. A later run, with the problem gone, populates everything.
set -uo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

if ! command -v timeout >/dev/null 2>&1 && ! command -v gtimeout >/dev/null 2>&1; then
    echo "  SKIP  neither timeout nor gtimeout is installed; the budget is not enforced"
    exit 0
fi

# `hang::` URLs run `git-remote-hang`; allow that transport next to file.
export GIT_ALLOW_PROTOCOL=file:hang

SANDBOX="$(sandbox submodule-budget)"
trap 'rm -rf "$SANDBOX"' EXIT

# A remote helper that never answers, standing in for a stalled network. It
# records its PID so the test can tell its own leftover process from any other.
mkdir "$SANDBOX/bin"
printf '#!/bin/bash\necho $$ > "%s/helper.pid"\nexec sleep 61\n' "$SANDBOX" > "$SANDBOX/bin/git-remote-hang"
chmod +x "$SANDBOX/bin/git-remote-hang"
export PATH="$SANDBOX/bin:$PATH"

make_origin "$SANDBOX"
make_sub_origin "$SANDBOX" slow   # reachable only through the hanging helper at first
make_sub_origin "$SANDBOX" fast
SLOW_SHA="$(git -C "$SANDBOX/slow-seed" rev-parse HEAD)"

# `slow` is declared first, with a hanging URL, so it exhausts the budget before
# `fast` is reached. The gitlink is written directly: `submodule add` would clone.
git -C "$SANDBOX/seed" update-index --add --cacheinfo "160000,$SLOW_SHA,slow"
printf '[submodule "slow"]\n\tpath = slow\n\turl = hang::nowhere\n' > "$SANDBOX/seed/.gitmodules"
git -C "$SANDBOX/seed" add .gitmodules
git -C "$SANDBOX/seed" commit -qm "add slow"
git -C "$SANDBOX/seed" push -q origin HEAD
attach_submodule "$SANDBOX" fast
make_clone "$SANDBOX" clone
CLONE="$SANDBOX/clone"

echo "--- a hung clone is cut off, cleaned up, and the rest is skipped ---"
start=$SECONDS
out="$(GIT_PLUGIN_SUBMODULE_INIT_BUDGET=2 bash "$HOOKS/ensure-submodules.sh" -C "$CLONE" 2>&1)"
rc=$?
elapsed=$((SECONDS - start))
check "the script still exits 0" "0" "$rc"
check "it returned within seconds of the budget, not after the hang" "yes" \
      "$([[ "$elapsed" -le 15 ]] && echo yes || echo no)"
check "the timeout warning names the budget" "yes" \
      "$([[ "$out" == *"could not initialize slow within 2s"* ]] && echo yes || echo no)"
check "and the command to run by hand" "yes" \
      "$([[ "$out" == *"submodule update --init -- 'slow'"* ]] && echo yes || echo no)"
check "the later submodule is skipped, not started" "yes" \
      "$([[ "$out" == *"skipped fast: the 2s submodule budget is spent"* ]] && echo yes || echo no)"
check "no half-populated slow is left" "no" "$([[ -e "$CLONE/slow/.git" ]] && echo yes || echo no)"
check "slow's folder is empty again" "0" "$(ls -A "$CLONE/slow" | wc -l | tr -d ' ')"
check "no module gitdir is left for slow" "no" \
      "$([[ -e "$CLONE/.git/modules/slow" ]] && echo yes || echo no)"
check "fast is not populated" "no" "$([[ -e "$CLONE/fast/.git" ]] && echo yes || echo no)"
check "the hung helper process was killed" "no" \
      "$(kill -0 "$(cat "$SANDBOX/helper.pid" 2>/dev/null)" 2>/dev/null && echo yes || echo no)"
echo

echo "--- once the cause is gone, the next run populates both ---"
git -C "$CLONE" config submodule.slow.url "$SANDBOX/slow.git"
out="$(bash "$HOOKS/ensure-submodules.sh" -C "$CLONE" 2>&1)"
check "slow is populated" "yes" "$([[ -e "$CLONE/slow/.git" ]] && echo yes || echo no)"
check "fast is populated" "yes" "$([[ -e "$CLONE/fast/.git" ]] && echo yes || echo no)"
check "no warnings" "no" "$([[ "$out" == *"could not"* || "$out" == *"skipped"* ]] && echo yes || echo no)"
echo

echo "--- GIT_PLUGIN_SUBMODULE_INIT_BUDGET=0 lifts the limit ---"
make_clone "$SANDBOX" unbounded
git -C "$SANDBOX/unbounded" config submodule.slow.url "$SANDBOX/slow.git"
GIT_PLUGIN_SUBMODULE_INIT_BUDGET=0 bash "$HOOKS/ensure-submodules.sh" -C "$SANDBOX/unbounded" >/dev/null 2>&1
check "both populated with no limit" "yes" \
      "$([[ -e "$SANDBOX/unbounded/slow/.git" && -e "$SANDBOX/unbounded/fast/.git" ]] && echo yes || echo no)"

report
