#!/bin/bash
# pj_sbx_teardown_test.sh
#
# Plain-shell tests for bin/pj-sbx-teardown.
#
# `--help`/`-h` must print the script's own header comment as usage and exit 0
# without performing any teardown -- no `limactl stop`/`delete` attempted, and
# no existing render artifact removed -- and must short-circuit before the
# "must be run from inside a git repository" check.
#
# The stop/delete path runs against a real throwaway repo and worktree, with
# the stateful limactl stub (sandbox/test/stubs/limactl) on PATH: the VM is
# stopped before the integrity check, an already-stopped or already-deleted VM
# still gets its SSH entry and render artifacts cleaned up, and a failed check
# leaves the VM stopped but not deleted. No VM, and $HOME is never touched.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
SANDBOX_DIR="$(cd -P "$TEST_DIR/.." && pwd)"
DOTFILES_HOME="$(cd -P "$SANDBOX_DIR/.." && pwd)"
TEARDOWN="$DOTFILES_HOME/bin/pj-sbx-teardown"

. "$DOTFILES_HOME/test/assert.sh"
. "$SANDBOX_DIR/lib/gitdir_guard.sh"

# A plain tmpdir, deliberately NOT a git repository -- a real teardown
# would fail fast here; --help must never reach that check at all.
non_repo_dir="$(mktemp -d)"

sandbox_worktree_root="$(mktemp -d)"
mkdir -p "$sandbox_worktree_root/myrepo/lima-configs"
fixture_config="$sandbox_worktree_root/myrepo/lima-configs/fixture-task.yaml"
touch "$fixture_config"

run_teardown() {
	if teardown_output="$(cd "$non_repo_dir" && SANDBOX_WORKTREE_ROOT="$sandbox_worktree_root" "$TEARDOWN" "$@" 2>&1)"; then
		teardown_rc=0
	else
		teardown_rc=$?
	fi
}

for help_flag in --help -h; do
	run_teardown "$help_flag"

	if [ "$teardown_rc" -eq 0 ]; then
		echo "PASS: pj-sbx-teardown $help_flag exits 0 (even outside a git repository)"
	else
		echo "FAIL: pj-sbx-teardown $help_flag exits 0 (got exit $teardown_rc, output: $teardown_output)"
		failures=$((failures + 1))
	fi

	case "$teardown_output" in
	*"pj-sbx-teardown"*"Usage: pj-sbx-teardown"*) echo "PASS: pj-sbx-teardown $help_flag prints its header comment as usage" ;;
	*) echo "FAIL: pj-sbx-teardown $help_flag prints its header comment as usage (got: $teardown_output)"; failures=$((failures + 1)) ;;
	esac

	if [ -e "$fixture_config" ]; then
		echo "PASS: pj-sbx-teardown $help_flag leaves an existing render artifact untouched"
	else
		echo "FAIL: pj-sbx-teardown $help_flag leaves an existing render artifact untouched"
		failures=$((failures + 1))
	fi
done

# fixture-task --help: --help must win even with a task-name argument
# present.
run_teardown fixture-task --help
if [ "$teardown_rc" -eq 0 ]; then
	echo "PASS: pj-sbx-teardown <task-name> --help exits 0"
else
	echo "FAIL: pj-sbx-teardown <task-name> --help exits 0 (got exit $teardown_rc, output: $teardown_output)"
	failures=$((failures + 1))
fi

if [ -e "$fixture_config" ]; then
	echo "PASS: pj-sbx-teardown <task-name> --help leaves an existing render artifact untouched"
else
	echo "FAIL: pj-sbx-teardown <task-name> --help leaves an existing render artifact untouched"
	failures=$((failures + 1))
fi

rm -rf "$non_repo_dir" "$sandbox_worktree_root"

# --- stop and delete, against the stateful limactl stub ---

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

fixture_root="$(mktemp -d)"
trap 'rm -rf "$fixture_root"' EXIT

repo="$fixture_root/myrepo"
git init -q "$repo"
git -C "$repo" commit -q --allow-empty -m init
worktree="$fixture_root/myrepo-worktree-task"
git -C "$repo" worktree add -q -b task "$worktree"

sandbox_root="$fixture_root/sandboxes"
configs="$sandbox_root/myrepo/lima-configs"
mkdir -p "$configs"
ssh_include="$fixture_root/pj-sandbox-config"
lima_state="$fixture_root/lima-state"
lima_log="$fixture_root/lima.log"

# reset_sandbox VM_STATE -- a freshly spawned sandbox for task "task": render
# artifact, worktree record, integrity manifest, an SSH entry beside another
# task's, and a VM in VM_STATE (Running, Stopped, or "none" for no VM).
reset_sandbox() {
	rm -f "$repo/.git/hooks/post-checkout"
	: > "$configs/task.yaml"
	printf '%s\n' "$worktree" > "$configs/task.worktree"
	sandbox_gitdir_manifest_write "$repo/.git" "$configs/task.gitdir-manifest"
	printf 'Host other\n  HostName 127.0.0.1\n\nHost task\n  HostName 127.0.0.1\n  Port 60022\n\n' > "$ssh_include"
	if [ "$1" = none ]; then rm -f "$lima_state"; else echo "$1" > "$lima_state"; fi
	: > "$lima_log"
}

# run_stub_teardown ARGS... -- from the repo, with the limactl stub on PATH.
run_stub_teardown() {
	if out="$(cd "$repo" && PATH="$SANDBOX_DIR/test/stubs:$PATH" \
		LIMA_STUB_STATE="$lima_state" LIMA_STUB_LOG="$lima_log" \
		SANDBOX_WORKTREE_ROOT="$sandbox_root" \
		SANDBOX_SSH_INCLUDE_FILE="$ssh_include" \
		"$TEARDOWN" "$@" 2>&1)"; then
		rc=0
	else
		rc=$?
	fi
}

# line_of PATTERN -- the first line number in the limactl log matching PATTERN.
line_of() { grep -n -- "$1" "$lima_log" | head -1 | cut -d: -f1; }

assert_cleaned_up() {
	assert_not_ok "$1: the render artifact is removed" test -e "$configs/task.yaml"
	assert_not_ok "$1: the manifest is removed" test -e "$configs/task.gitdir-manifest"
	assert_not_ok "$1: the worktree record is removed" test -e "$configs/task.worktree"
	assert_not_contains "$(cat "$ssh_include")" "Host task" "$1: its SSH entry is removed"
	assert_contains "$(cat "$ssh_include")" "Host other" "$1: another task's SSH entry stays"
	assert_ok "$1: the worktree stays" test -f "$worktree/.git"
}

# A running VM is stopped, then checked, then deleted.
reset_sandbox Running
run_stub_teardown task
assert_exit_code 0 "$rc" "a running, clean sandbox tears down${out:+: $out}"
assert_contains "$(cat "$lima_log")" "limactl stop task" "the VM is stopped"
assert_contains "$(cat "$lima_log")" "limactl delete --force task" "and deleted with --force"
assert_ok "stop comes before delete" test "$(line_of 'limactl stop')" -lt "$(line_of 'limactl delete')"
assert_contains "$out" "integrity check passed" "the integrity check ran"
assert_not_ok "the VM is gone" test -e "$lima_state"
assert_cleaned_up "running VM"

# The guest writes a hook in the moment before it stops. Checking before the
# stop would miss it; checking after catches it.
reset_sandbox Running
LIMA_STUB_ON_STOP="printf '#!/bin/sh\necho pwned\n' > '$repo/.git/hooks/post-checkout'" run_stub_teardown task
assert_exit_code 1 "$rc" "a hook written as the VM stops is caught: the check runs after the stop"
assert_contains "$out" "APPEARED: hooks/post-checkout" "naming the hook"
assert_contains "$out" "VM is stopped but nothing has been deleted" "and saying what state it left"
assert_not_contains "$(cat "$lima_log")" "delete" "the VM isn't deleted"
assert_eq "Stopped" "$(cat "$lima_state" 2>/dev/null)" "it's left stopped"
assert_ok "the render artifact stays for inspection" test -e "$configs/task.yaml"
assert_contains "$(cat "$ssh_include")" "Host task" "and so does the SSH entry"

run_stub_teardown task --force
assert_exit_code 0 "$rc" "--force then tears the stopped VM down${out:+: $out}"
assert_contains "$(cat "$lima_log")" "limactl delete --force task" "deleting it"
assert_cleaned_up "--force after a failed check"

# The usual state after a host reboot: Lima errors on stopping a stopped VM.
reset_sandbox Stopped
run_stub_teardown task
assert_exit_code 0 "$rc" "a stopped VM tears down${out:+: $out}"
assert_not_contains "$out" "expected status" "without tripping over limactl stop's error"
assert_contains "$(cat "$lima_log")" "limactl delete --force task" "the stopped VM is deleted"
assert_not_ok "the VM is gone" test -e "$lima_state"
assert_cleaned_up "stopped VM"

# No VM at all: deleted out of band, or by an earlier teardown.
reset_sandbox none
run_stub_teardown task
assert_exit_code 0 "$rc" "a sandbox whose VM is already gone tears down${out:+: $out}"
assert_contains "$out" "already gone" "saying the VM was already gone"
assert_not_contains "$(cat "$lima_log")" "delete" "with no delete attempted"
assert_cleaned_up "no VM"

# A failed delete is reported, but the rest is still cleaned up.
reset_sandbox Stopped
LIMA_STUB_FAIL_DELETE=1 run_stub_teardown task
assert_exit_code 1 "$rc" "a failed delete makes teardown fail"
assert_contains "$out" "delete it by hand" "saying what's left to do"
assert_cleaned_up "failed delete"

# The worktree's .git repointed at a gitdir the guest built.
reset_sandbox Running
cp "$worktree/.git" "$fixture_root/dotgit.bak"
printf 'gitdir: %s\n' "$fixture_root/evil/.git" > "$worktree/.git"
run_stub_teardown task
assert_exit_code 1 "$rc" "a repointed worktree .git fails teardown's integrity check"
assert_contains "$out" "REDIRECTED: $worktree/.git" "naming the redirected .git"
assert_not_contains "$(cat "$lima_log")" "delete" "and the VM isn't deleted"
cp "$fixture_root/dotgit.bak" "$worktree/.git"

assert_report
