#!/bin/bash
# pj_sbx_publish_test.sh
#
# Integration tests for bin/pj-sbx-publish: integrity first, a stack built on
# the worktree's own branch re-pointed at the plan's trunk, submit only when
# told to, teardown on request, and the unstacked fallback.
#
# A real throwaway repo cloned from a bare origin (so origin/HEAD exists), with
# a linked worktree standing in for a sandbox's, the gh-stack stub
# (agents/test/stubs/gh) and a limactl stub on PATH. No VM, no network, and
# $HOME is never touched.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
SANDBOX_DIR="$(cd -P "$TEST_DIR/.." && pwd)"
DOTFILES_HOME="$(cd -P "$SANDBOX_DIR/.." && pwd)"

. "$DOTFILES_HOME/test/assert.sh"
. "$SANDBOX_DIR/lib/gitdir_guard.sh"

PUBLISH="$DOTFILES_HOME/bin/pj-sbx-publish"
STUBS="$DOTFILES_HOME/agents/test/stubs"

fixture_root="$(mktemp -d)"
trap 'rm -rf "$fixture_root"' EXIT

stub_bin="$fixture_root/stub-bin"
mkdir -p "$stub_bin"
printf '#!/bin/sh\nexit 1\n' > "$stub_bin/limactl"
chmod +x "$stub_bin/limactl"

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

# make_task NAME [PLACEHOLDER_COMMITS] -- a repo "NAME" cloned from a bare
# origin, with a sandbox-style worktree for task "task" beside it, its path
# recorded and its integrity manifest written. The worktree's branch gets
# PLACEHOLDER_COMMITS commits of its own (default 0). Sets $repo, $worktree,
# $sandbox_root.
make_task() {
	local base="$fixture_root/$1"
	mkdir -p "$base"
	git init -q --bare -b main "$base/origin.git"
	git clone -q "$base/origin.git" "$base/repo" 2>/dev/null
	repo="$base/repo"
	git -C "$repo" commit -q --allow-empty -m init
	git -C "$repo" push -q origin main 2>/dev/null
	git -C "$repo" remote set-head origin main >/dev/null
	worktree="$base/repo-worktree-task"
	git -C "$repo" worktree add -q -b task "$worktree"
	local n=0
	while [ "$n" -lt "${2:-0}" ]; do
		n=$((n + 1))
		git -C "$worktree" commit -q --allow-empty -m "prework $n"
	done
	sandbox_root="$base/sandboxes"
	mkdir -p "$sandbox_root/repo/lima-configs"
	printf '%s\n' "$worktree" > "$sandbox_root/repo/lima-configs/task.worktree"
	: > "$sandbox_root/repo/lima-configs/task.yaml"
	sandbox_gitdir_manifest_write "$repo/.git" "$sandbox_root/repo/lima-configs/task.gitdir-manifest"
}

# build_stack -- two layers, l/01 and l/02, one commit each, on the worktree's
# checked-out branch, plus a plan in the worktree naming them with Trunk: main.
build_stack() {
	(
		cd "$worktree"
		PATH="$STUBS:$PATH"
		gh stack init --base "$(git branch --show-current)" l/01 >/dev/null </dev/null
		git commit -q --allow-empty -m "layer 1"
		gh stack add l/02 >/dev/null </dev/null
		git commit -q --allow-empty -m "layer 2"
		mkdir -p issues
		printf '# Plan\n\nStatus: approved (2026-12-01)\nTrunk: main\n\n## Stack\n\n| # | Branch | Delivers | Depends on | ~non-test lines |\n|---|---|---|---|---|\n| 1 | l/01 | US-1 | trunk | 10 |\n| 2 | l/02 | US-2 | 1 | 10 |\n' > issues/plan.md
	)
	# issues/ is gitignored working state in real projects.
	printf 'issues/\n' >> "$repo/.git/info/exclude"
	sandbox_gitdir_manifest_write "$repo/.git" "$sandbox_root/repo/lima-configs/task.gitdir-manifest"
}

gh_log() { cat "$repo/.git/stub-gh.log" 2>/dev/null || true; }
stack_trunk() { (cd "$worktree" && PATH="$STUBS:$PATH" gh stack view --json </dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["trunk"])'); }

# run_publish ARGS... -- from the origin repo, stdin not a terminal.
run_publish() {
	if out="$(cd "$repo" && PATH="$STUBS:$stub_bin:$PATH" \
		SANDBOX_WORKTREE_ROOT="$sandbox_root" \
		SANDBOX_SSH_INCLUDE_FILE="$fixture_root/ssh-include" \
		NO_COLOR=1 "$PUBLISH" "$@" </dev/null 2>&1)"; then
		rc=0
	else
		rc=$?
	fi
}

: > "$fixture_root/ssh-include"

# --- a stack built on a worktree branch with work of its own ---

make_task repointed 1
build_stack
run_publish task --yes
assert_exit_code 0 "$rc" "publishing a stack built on the worktree's branch succeeds${out:+: $out}"
log="$(gh_log)"
assert_contains "$log" "stack unstack --local" "the old record is dropped (local tracking only)"
assert_contains "$log" "stack init --base main l/01 l/02" "and the layers are adopted onto the plan's trunk, bottom first"
assert_ok "dropping comes before adopting" \
	test "$(grep -n 'unstack --local' <<<"$log" | cut -d: -f1)" -lt "$(grep -n 'init --base main l/01' <<<"$log" | cut -d: -f1)"
assert_eq "main" "$(stack_trunk)" "the stack now publishes against main"
assert_contains "$out" "issues/plan.md" "it says where the trunk came from"
assert_contains "$out" "1 commit(s) that main doesn't" "and warns that layer 1's pull request carries the branch's own commit"
assert_contains "$log" "stack submit" "--yes submits"
assert_contains "$out" "pj-sbx-teardown task" "and points at teardown without doing it"
assert_ok "the VM's config is left alone" test -e "$sandbox_root/repo/lima-configs/task.yaml"

# --- a stack already on the trunk, nobody to say yes ---

make_task on-trunk
build_stack
# The stack started on the placeholder; with no commits of its own the loop
# would have built on main, so model that.
(cd "$worktree" && PATH="$STUBS:$PATH" gh stack unstack --local >/dev/null </dev/null && PATH="$STUBS:$PATH" gh stack init --base main l/01 l/02 >/dev/null </dev/null)
: > "$repo/.git/stub-gh.log"
run_publish task
assert_exit_code 0 "$rc" "a non-interactive run without --yes exits 0${out:+: $out}"
log="$(gh_log)"
assert_not_contains "$log" "unstack" "a stack already on the trunk isn't re-pointed"
assert_not_contains "$log" "stack submit" "and nothing is submitted without a yes"
assert_contains "$out" "Not submitted" "it says so"
assert_contains "$out" "gh stack submit" "and prints the command"

# --- --trunk wins over the plan ---

make_task explicit-trunk
build_stack
git -C "$repo" branch release main
run_publish task --trunk release
assert_exit_code 0 "$rc" "--trunk names the branch to publish against${out:+: $out}"
assert_contains "$(gh_log)" "stack init --base release l/01 l/02" "the stack is adopted onto it, not the plan's trunk"

# --- integrity failure: refused before any gh call ---

make_task tampered
build_stack
: > "$repo/.git/stub-gh.log"
printf '#!/bin/sh\necho pwned\n' > "$repo/.git/hooks/post-checkout"
run_publish task --yes
assert_exit_code 1 "$rc" "a sandbox that wrote a hook into the host's git dir is refused"
assert_contains "$out" "integrity" "naming the integrity check"
assert_eq "" "$(gh_log)" "and no gh command ran"

# --- --teardown ---

make_task teardown
build_stack
run_publish task --yes --teardown
assert_exit_code 0 "$rc" "submit then teardown succeeds${out:+: $out}"
assert_contains "$out" "torn down" "--teardown tears the sandbox down after submitting"
assert_not_ok "the VM's config is gone" test -e "$sandbox_root/repo/lima-configs/task.yaml"
assert_ok "the worktree stays" test -d "$worktree"

# --- an unstacked task ---

make_task unstacked 1
run_publish task
assert_exit_code 0 "$rc" "an unstacked task without --yes exits 0${out:+: $out}"
assert_contains "$out" "unstacked task, on task" "it says the task has no stack"
assert_contains "$out" "push -u origin task" "and prints the push command"
assert_eq "" "$(git -C "$repo" ls-remote origin refs/heads/task)" "without pushing"

run_publish task --yes
assert_exit_code 0 "$rc" "an unstacked task with --yes is pushed${out:+: $out}"
assert_ok "the branch is on origin" test -n "$(git -C "$repo" ls-remote origin refs/heads/task)"
assert_ok "--yes alone doesn't tear down" test -e "$sandbox_root/repo/lima-configs/task.yaml"

# --- the VM is stopped before the check, and the check before any push ---
#
# The stateful limactl stub (sandbox/test/stubs/limactl) logs into the same
# file as the gh stub, so the one log shows the order things happened in.

lima_state="$fixture_root/lima-state"

# run_publish_vm ARGS... -- run_publish with a VM in $lima_state.
run_publish_vm() {
	if out="$(cd "$repo" && PATH="$STUBS:$SANDBOX_DIR/test/stubs:$PATH" \
		LIMA_STUB_STATE="$lima_state" LIMA_STUB_LOG="$repo/.git/stub-gh.log" \
		SANDBOX_WORKTREE_ROOT="$sandbox_root" \
		SANDBOX_SSH_INCLUDE_FILE="$fixture_root/ssh-include" \
		NO_COLOR=1 "$PUBLISH" "$@" </dev/null 2>&1)"; then
		rc=0
	else
		rc=$?
	fi
}

# log_line PATTERN -- the first line number in the shared log matching PATTERN.
log_line() { grep -n -- "$1" "$repo/.git/stub-gh.log" | head -1 | cut -d: -f1; }

make_task ordering
build_stack
: > "$repo/.git/stub-gh.log"
echo Running > "$lima_state"
run_publish_vm task --yes
assert_exit_code 0 "$rc" "publishing from a running sandbox succeeds${out:+: $out}"
log="$(gh_log)"
assert_contains "$log" "limactl stop task" "the VM is stopped"
assert_ok "before the first gh command" test "$(log_line 'limactl stop')" -lt "$(log_line '^stack ')"
assert_ok "and so before the submit" test "$(log_line 'limactl stop')" -lt "$(log_line 'stack submit')"
assert_eq "Stopped" "$(cat "$lima_state")" "it's left stopped"
assert_contains "$out" "stays stopped" "and the output says so"

# The guest writes a hook in the moment before it stops: checking before the
# stop would miss it.
make_task stop-then-verify
build_stack
: > "$repo/.git/stub-gh.log"
echo Running > "$lima_state"
LIMA_STUB_ON_STOP="printf '#!/bin/sh\necho pwned\n' > '$repo/.git/hooks/post-checkout'" run_publish_vm task --yes
assert_exit_code 1 "$rc" "a hook written as the VM stops is caught: the check runs after the stop"
assert_contains "$out" "APPEARED: hooks/post-checkout" "naming the hook"
assert_not_contains "$(gh_log)" "stack " "and no gh command ran"

# A VM that's already stopped is fine.
make_task already-stopped
build_stack
echo Stopped > "$lima_state"
run_publish_vm task --yes
assert_exit_code 0 "$rc" "publishing with the VM already stopped succeeds${out:+: $out}"
assert_not_contains "$out" "expected status" "without tripping over limactl stop's error"

# --- the worktree's .git repointed at a gitdir the sandbox built ---

payload_marker="$fixture_root/payload-ran"
printf '#!/bin/sh\ntouch "%s"\nexit 1\n' "$payload_marker" > "$fixture_root/payload.sh"
chmod +x "$fixture_root/payload.sh"

make_task redirected 1
git init -q "$fixture_root/evil"
git -C "$fixture_root/evil" config core.fsmonitor "$fixture_root/payload.sh"
cp "$worktree/.git" "$fixture_root/dotgit.bak"
printf 'gitdir: %s\n' "$fixture_root/evil/.git" > "$worktree/.git"
git -C "$worktree" status --porcelain >/dev/null 2>&1 || true
assert_ok "precondition: git status in the repointed worktree runs the planted fsmonitor" test -e "$payload_marker"
rm -f "$payload_marker"
: > "$repo/.git/stub-gh.log"
run_publish task --yes
assert_exit_code 1 "$rc" "a sandbox whose worktree .git was repointed is refused"
assert_contains "$out" "REDIRECTED: $worktree/.git" "naming the redirected .git"
assert_not_ok "and the planted fsmonitor never ran" test -e "$payload_marker"
assert_eq "" "$(gh_log)" "nor did any gh command"
assert_eq "" "$(git -C "$repo" ls-remote origin refs/heads/task)" "and nothing was pushed"

# --- host-side git runs no fsmonitor and no hooks, even ones recorded at spawn ---
#
# A config or hook that was already there at spawn passes verification, so
# hardening has to hold on its own. The push runs no pre-push hook either:
# hooks can run files the sandbox wrote.

make_task hardened 1
git -C "$repo" config core.fsmonitor "$fixture_root/payload.sh"
printf '#!/bin/sh\ntouch "%s"\n' "$fixture_root/pre-push-ran" > "$repo/.git/hooks/pre-push"
chmod +x "$repo/.git/hooks/pre-push"
sandbox_gitdir_manifest_write "$repo/.git" "$sandbox_root/repo/lima-configs/task.gitdir-manifest"
rm -f "$payload_marker"
run_publish task --yes
assert_exit_code 0 "$rc" "an unstacked task is pushed${out:+: $out}"
assert_ok "the branch is on origin" test -n "$(git -C "$repo" ls-remote origin refs/heads/task)"
assert_not_ok "with no fsmonitor run from the repo's config" test -e "$payload_marker"
assert_not_ok "and no pre-push hook run" test -e "$fixture_root/pre-push-ran"
git -C "$repo" config --unset core.fsmonitor

# --- usage ---

run_publish
assert_exit_code 1 "$rc" "no task name is a usage error"
run_publish --help
assert_exit_code 0 "$rc" "--help succeeds"
assert_contains "$out" "gh stack submit" "and describes what it does"

assert_report
