#!/bin/bash
# root_owner_test.sh
#
# Two repos with the same directory name (a/fire and b/fire) map to the same
# per-repo sandbox root. The root records its owner's gitdir in `.origin`, and
# spawn, teardown (with or without --force) and verify run from the other repo
# are refused before they touch the owner's VM or files. A root from before
# owners were recorded is adopted by the first repo to use it. Runs against
# the stateful limactl stub; no VM, and $HOME is a fixture directory.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
SANDBOX_DIR="$(cd -P "$TEST_DIR/.." && pwd)"
DOTFILES_HOME="$(cd -P "$SANDBOX_DIR/.." && pwd)"
SPAWN="$DOTFILES_HOME/bin/pj-sbx-spawn"
TEARDOWN="$DOTFILES_HOME/bin/pj-sbx-teardown"
VERIFY="$DOTFILES_HOME/bin/pj-sbx-verify"

. "$DOTFILES_HOME/test/assert.sh"

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

fixture_root="$(mktemp -d)"
fixture_root="$(cd -P "$fixture_root" && pwd)"
trap 'rm -rf "$fixture_root"' EXIT

repo_a="$fixture_root/a/fire"
repo_b="$fixture_root/b/fire"
for repo in "$repo_a" "$repo_b"; do
	mkdir -p "$repo"
	git -c init.defaultBranch=main init -q "$repo"
	git -C "$repo" commit -q --allow-empty -m init
done

sandbox_root="$fixture_root/sandboxes"
configs="$sandbox_root/fire/lima-configs"
lima_state="$fixture_root/lima-state"
lima_log="$fixture_root/lima.log"
ssh_include="$fixture_root/pj-sandbox-config"
mkdir -p "$fixture_root/home"
: > "$ssh_include"

# run_in REPO COMMAND ARGS... -- with the limactl stub on PATH.
run_in() {
	run_repo="$1"
	shift
	if out="$(cd "$run_repo" && PATH="$SANDBOX_DIR/test/stubs:$PATH" HOME="$fixture_root/home" \
		LIMA_STUB_STATE="$lima_state" LIMA_STUB_LOG="$lima_log" \
		SANDBOX_WORKTREE_ROOT="$sandbox_root" \
		SANDBOX_SSH_INCLUDE_FILE="$ssh_include" \
		NO_COLOR=1 "$@" 2>&1)"; then
		rc=0
	else
		rc=$?
	fi
}

# --- a/fire spawns "task": the root is created and records a/fire as owner ---

run_in "$repo_a" "$SPAWN" task --template none
# The stub doesn't implement `limactl start`, so spawn stops there.
assert_contains "$(cat "$lima_log")" "limactl start --name task" "a/fire's spawn gets as far as limactl start"
assert_eq "" "$(ls "$sandbox_root/.ports" 2>/dev/null)" "the failed spawn releases its SSH port lock"
assert_eq "$repo_a/.git" "$(cat "$sandbox_root/fire/.origin" 2>/dev/null)" "spawn records the owning repo's gitdir in the root's .origin"
assert_not_contains "$out" "no recorded owner" "a root spawn creates is claimed without a note"
assert_ok "a/fire's config is rendered" test -s "$configs/task.yaml"

# a/fire's VM is up from here on.
echo Running > "$lima_state"
: > "$lima_log"

# assert_refused LABEL -- the last run from b/fire was refused and left a/fire's
# sandbox exactly as it was.
assert_refused() {
	assert_exit_code 1 "$rc" "$1 from b/fire is refused"
	assert_contains "$out" "belongs to the repo at '$repo_a/.git', not this one ('$repo_b/.git')" "$1: naming both repos"
	assert_not_contains "$(cat "$lima_log")" "stop" "$1: a/fire's VM isn't stopped"
	assert_not_contains "$(cat "$lima_log")" "delete" "$1: a/fire's VM isn't deleted"
	assert_eq "Running" "$(cat "$lima_state" 2>/dev/null)" "$1: a/fire's VM is still running"
	assert_ok "$1: a/fire's config stays" test -s "$configs/task.yaml"
	assert_ok "$1: a/fire's manifest stays" test -s "$configs/task.gitdir-manifest"
	assert_eq "$fixture_root/a/fire-worktree-task" "$(cat "$configs/task.worktree" 2>/dev/null)" "$1: a/fire's worktree record stays"
	assert_eq "$repo_a/.git" "$(cat "$sandbox_root/fire/.origin")" "$1: the root still belongs to a/fire"
}

# --- b/fire can't touch it ---

run_in "$repo_b" "$TEARDOWN" task
assert_refused "teardown"

run_in "$repo_b" "$TEARDOWN" task --force
assert_refused "teardown --force"

run_in "$repo_b" "$VERIFY" task
assert_refused "verify"

run_in "$repo_b" "$SPAWN" other-task --template none
assert_refused "spawn"
assert_not_contains "$(cat "$lima_log")" "start" "spawn from b/fire never starts a VM"
assert_not_ok "spawn from b/fire creates no worktree" test -e "$fixture_root/b/fire-worktree-other-task"
assert_not_ok "nor a config in a/fire's root" test -e "$configs/other-task.yaml"

# --- a/fire still can ---

run_in "$repo_a" "$VERIFY" task
assert_exit_code 0 "$rc" "verify from a/fire still passes${out:+: $out}"

run_in "$repo_a" "$TEARDOWN" task
assert_exit_code 0 "$rc" "teardown from a/fire still works${out:+: $out}"
assert_contains "$(cat "$lima_log")" "limactl delete --force task" "deleting a/fire's VM"

# --- a root from before owners were recorded ---

sandbox_root="$fixture_root/legacy-sandboxes"
mkdir -p "$sandbox_root/fire/lima-configs"
run_in "$repo_b" "$VERIFY" task
assert_contains "$out" "had no recorded owner -- recorded this repo ('$repo_b/.git') as its owner" "a root with no .origin is adopted, with a note"
assert_eq "$repo_b/.git" "$(cat "$sandbox_root/fire/.origin" 2>/dev/null)" "by the first repo that uses it"

run_in "$repo_a" "$VERIFY" task
assert_exit_code 1 "$rc" "after which the other same-named repo is refused"
assert_contains "$out" "belongs to the repo at '$repo_b/.git'" "naming the adopter"

# --- no root at all: teardown/verify don't create one ---

sandbox_root="$fixture_root/no-sandboxes"
run_in "$repo_a" "$TEARDOWN" task
assert_exit_code 1 "$rc" "teardown with no sandbox root fails"
assert_contains "$out" "no sandbox named 'task' found" "saying there's no such sandbox"
assert_not_ok "without creating the root" test -e "$sandbox_root/fire"

assert_report
