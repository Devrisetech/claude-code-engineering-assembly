#!/bin/bash
# A submodule declared `shallow = true` in .gitmodules is populated at depth 1
# even when the superproject pins a commit BEHIND the remote tip. git honors the
# key for the initial clone only; without an explicit --depth the follow-up fetch
# of the pinned commit pulls the whole history (gigabytes for a large vendored
# tree, which is what used to run the SessionStart hook into its kill timeout).
set -uo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# See test-submodule-sync.sh: the permission must reach the plugin's own
# `git submodule update`, and only the environment gets through.
export GIT_ALLOW_PROTOCOL=file

SANDBOX="$(sandbox submodule-shallow)"
trap 'rm -rf "$SANDBOX"' EXIT

make_origin "$SANDBOX"
make_sub_origin "$SANDBOX" big   # one commit (s1)
git -C "$SANDBOX/big.git" config uploadpack.allowReachableSHA1InWant true
advance_sub_origin "$SANDBOX" big s2
advance_sub_origin "$SANDBOX" big s3

# The superproject pins s2; the remote tip is s3. A file:// URL is required:
# for a plain path git clones locally and ignores --depth.
S1="$(git -C "$SANDBOX/big-seed" rev-parse HEAD~2)"
PIN="$(git -C "$SANDBOX/big-seed" rev-parse HEAD~1)"
TIP="$(git -C "$SANDBOX/big-seed" rev-parse HEAD)"
git -C "$SANDBOX/seed" -c protocol.file.allow=always \
    submodule add -q "file://$SANDBOX/big.git" big 2>/dev/null
git -C "$SANDBOX/seed/big" checkout -q "$PIN"
git -C "$SANDBOX/seed" config -f .gitmodules submodule.big.shallow true
git -C "$SANDBOX/seed" add .gitmodules big
git -C "$SANDBOX/seed" commit -qm "add big, pinned behind its tip"
git -C "$SANDBOX/seed" push -q origin HEAD

make_clone "$SANDBOX" clone
CLONE="$SANDBOX/clone"
check "the superproject pins the commit behind the tip" "$PIN" "$(git -C "$CLONE" rev-parse HEAD:big)"

echo "--- a shallow submodule pinned behind its tip is populated at depth 1 ---"
out="$(bash "$HOOKS/ensure-submodules.sh" -C "$CLONE" 2>&1)"
check "big is populated" "yes" "$([[ -e "$CLONE/big/.git" ]] && echo yes || echo no)"
check "big is attached to its branch at the remote tip" "main:$TIP" \
      "$(git -C "$CLONE/big" symbolic-ref --short -q HEAD):$(git -C "$CLONE/big" rev-parse HEAD)"
check "the pinned commit is in the object store" "yes" \
      "$(git -C "$CLONE/big" cat-file -e "$PIN" 2>/dev/null && echo yes || echo no)"
check "big is a shallow repository" "true" "$(git -C "$CLONE/big" rev-parse --is-shallow-repository)"
check "the pinned commit is fetched without its history" "1" \
      "$(git -C "$CLONE/big" rev-list --count "$PIN")"
check "the history before the pin is absent" "no" \
      "$(git -C "$CLONE/big" cat-file -e "$S1" 2>/dev/null && echo yes || echo no)"
check "and it reported the work" "yes" \
      "$([[ "$out" == *"initialized big"* ]] && echo yes || echo no)"
check "and said nothing misleading about local commits" "no" \
      "$([[ "$out" == *"cannot be fast-forwarded"* ]] && echo yes || echo no)"
check "a second run is silent" "" "$(bash "$HOOKS/ensure-submodules.sh" -C "$CLONE" 2>&1)"
echo

echo "--- a shallow submodule still fast-forwards when the gitlink advances ---"
advance_sub_origin "$SANDBOX" big s4
NEW_PIN="$(git -C "$SANDBOX/big-seed" rev-parse HEAD)"
git -C "$SANDBOX/seed/big" fetch -q origin
git -C "$SANDBOX/seed/big" checkout -q "$NEW_PIN"
git -C "$SANDBOX/seed" add big
git -C "$SANDBOX/seed" commit -qm "advance big to s4"
git -C "$SANDBOX/seed" push -q origin HEAD
git -C "$CLONE" fetch -q origin
git -C "$CLONE" merge --ff-only -q origin/main
out="$(bash "$HOOKS/ensure-submodules.sh" -C "$CLONE" 2>&1)"
check "big followed the new gitlink" "$NEW_PIN" "$(git -C "$CLONE/big" rev-parse HEAD)"
check "and reported the fast-forward" "yes" \
      "$([[ "$out" == *"fast-forwarded big"* ]] && echo yes || echo no)"
echo

echo "--- without 'shallow = true' the submodule keeps its full history ---"
git -C "$SANDBOX/seed" config -f .gitmodules --unset submodule.big.shallow
git -C "$SANDBOX/seed" add .gitmodules
git -C "$SANDBOX/seed" commit -qm "big is no longer shallow"
git -C "$SANDBOX/seed" push -q origin HEAD
make_clone "$SANDBOX" full
bash "$HOOKS/ensure-submodules.sh" -C "$SANDBOX/full" >/dev/null 2>&1
check "full clone is not shallow" "false" "$(git -C "$SANDBOX/full/big" rev-parse --is-shallow-repository)"
check "full clone has the whole history" "yes" \
      "$(git -C "$SANDBOX/full/big" cat-file -e "$S1" 2>/dev/null && echo yes || echo no)"

report
