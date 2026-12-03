#!/bin/bash
# pj_sbx_spawn_test.sh
#
# Plain-shell tests for bin/pj-sbx-spawn. The last block stubs `limactl` so
# spawn gets as far as creating its branch + worktree, to cover where a new
# task branch starts (`--from`, the default branch, the HEAD fallback) and
# where the template name comes from (`--template`, `.pj/sandbox-template`).
# Everything above it predates that and covers the `--base <name>` validation
# (issue 003), `--base list` (issue 004), `--ports <list>` validation
# (issue 005), `--help`/`-h` (issue 007, amended by issue 014 for
# `--post-create`'s doc line): missing/unrecognized `--base`
# or a non-numeric `--ports` value must all fail fast, before any git
# branch/worktree/VM gets created, and `--base list` must enumerate
# sandbox/templates/ live rather than a hardcoded name set. Actually
# allocating/forwarding ports
# (sandbox_allocate_ports) is covered at the unit level in task_test.sh --
# a successful `--ports` spawn needs a real `limactl start`, which the
# PRD's Testing Decisions deliberately leave untested by automation here
# too. Runs the real script as a subprocess against a real,
# throwaway git repo under a tmpdir -- same real-git-repo approach as
# worktree_test.sh -- rather than exercising the rest of the spawn flow
# (worktree creation, `limactl start`, SSH bootstrap), which the PRD's
# Testing Decisions deliberately leave untested by automation (no real
# Lima VM boots in CI). Spawn is pointed at fixture template directories
# through DOTFILES_SANDBOX_TEMPLATES_DIR and
# DOTFILES_SANDBOX_LOCAL_TEMPLATES_DIR -- the checked-in one a copy of the
# real sandbox/templates/ -- so the template-discovery cases can add and
# remove entries without ever writing into this repo's tree.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
SANDBOX_DIR="$(cd -P "$TEST_DIR/.." && pwd)"
DOTFILES_HOME="$(cd -P "$SANDBOX_DIR/.." && pwd)"
SPAWN="$DOTFILES_HOME/bin/pj-sbx-spawn"

. "$DOTFILES_HOME/test/assert.sh"

fixture_repo="$(mktemp -d)"
fixture_repo="$(cd -P "$fixture_repo" && pwd)"
git -C "$fixture_repo" init -q
git -C "$fixture_repo" -c user.email=test@example.com -c user.name=test commit -q --allow-empty -m init

# Isolated from the real $HOME even though neither case below should ever
# reach the point where this is read.
sandbox_worktree_root="$(mktemp -d)"

# Spawn reads templates from these instead of the repo's own directories.
# The local one starts out absent, the common case on a real machine.
fixture_templates_root="$(mktemp -d)"
trap 'rm -rf "$fixture_templates_root"' EXIT
fixture_templates_dir="$fixture_templates_root/templates"
cp -R "$DOTFILES_HOME/sandbox/templates" "$fixture_templates_dir"
fixture_local_templates_dir="$fixture_templates_root/local-templates"
export DOTFILES_SANDBOX_TEMPLATES_DIR="$fixture_templates_dir"
export DOTFILES_SANDBOX_LOCAL_TEMPLATES_DIR="$fixture_local_templates_dir"

run_spawn() {
	if spawn_output="$(cd "$fixture_repo" && SANDBOX_WORKTREE_ROOT="$sandbox_worktree_root" "$SPAWN" "$@" 2>&1)"; then
		spawn_rc=0
	else
		spawn_rc=$?
	fi
}

assert_no_worktree_created() {
	message="$1"

	worktree_count="$(git -C "$fixture_repo" worktree list | wc -l | tr -d ' ')"
	if [ "$worktree_count" = "1" ]; then
		echo "PASS: $message"
	else
		echo "FAIL: $message (worktree list has $worktree_count entries, expected just the main one)"
		failures=$((failures + 1))
	fi
}

# --- task name omitted entirely ---

run_spawn

if [ "$spawn_rc" -ne 0 ]; then
	echo "PASS: pj-sbx-spawn exits non-zero when the task name is omitted"
else
	echo "FAIL: pj-sbx-spawn exits non-zero when the task name is omitted"
	failures=$((failures + 1))
fi

case "$spawn_output" in
*--ports*) echo "PASS: pj-sbx-spawn's missing-task-name usage mentions --ports" ;;
*) echo "FAIL: pj-sbx-spawn's missing-task-name usage mentions --ports (got: $spawn_output)"; failures=$((failures + 1)) ;;
esac

for expected_name in $(ls -1 "$DOTFILES_HOME/sandbox/templates"); do
	case "$spawn_output" in
	*"$expected_name"*) echo "PASS: pj-sbx-spawn's missing-task-name usage lists --base name '$expected_name'" ;;
	*) echo "FAIL: pj-sbx-spawn's missing-task-name usage lists --base name '$expected_name' (got: $spawn_output)"; failures=$((failures + 1)) ;;
	esac
done

assert_no_worktree_created "pj-sbx-spawn creates no worktree when the task name is omitted"

# --- --base omitted entirely ---

run_spawn missing-base-task

if [ "$spawn_rc" -ne 0 ]; then
	echo "PASS: pj-sbx-spawn exits non-zero when --base is omitted"
else
	echo "FAIL: pj-sbx-spawn exits non-zero when --base is omitted"
	failures=$((failures + 1))
fi

assert_contains "$spawn_output" "--template <name> is required" "pj-sbx-spawn's missing-template error names --template"
assert_contains "$spawn_output" ".pj/sandbox-template" "pj-sbx-spawn's missing-template error mentions the per-repo .pj/sandbox-template file"

assert_no_worktree_created "pj-sbx-spawn creates no worktree when --base is omitted"

# --- --base given an unrecognized value ---

run_spawn bogus-base-task --base bogus-name

if [ "$spawn_rc" -ne 0 ]; then
	echo "PASS: pj-sbx-spawn exits non-zero for an unrecognized --base value"
else
	echo "FAIL: pj-sbx-spawn exits non-zero for an unrecognized --base value"
	failures=$((failures + 1))
fi

case "$spawn_output" in
*bogus-name*python3.12*|*bogus-name*"none"*) echo "PASS: pj-sbx-spawn's unrecognized-'--base' error lists the valid names" ;;
*) echo "FAIL: pj-sbx-spawn's unrecognized-'--base' error lists the valid names (got: $spawn_output)"; failures=$((failures + 1)) ;;
esac

assert_no_worktree_created "pj-sbx-spawn creates no worktree for an unrecognized --base value"

# --- --base given a comma-separated/multi-value name ---

run_spawn multi-base-task --base python3.12,node20

if [ "$spawn_rc" -ne 0 ]; then
	echo "PASS: pj-sbx-spawn rejects a comma-separated/multi-value --base"
else
	echo "FAIL: pj-sbx-spawn rejects a comma-separated/multi-value --base"
	failures=$((failures + 1))
fi

assert_no_worktree_created "pj-sbx-spawn creates no worktree for a comma-separated/multi-value --base"

# --- --ports given a non-numeric value (issue 005) ---

run_spawn bad-ports-task --base none --ports 8000,not-a-port

if [ "$spawn_rc" -ne 0 ]; then
	echo "PASS: pj-sbx-spawn exits non-zero for a non-numeric --ports value"
else
	echo "FAIL: pj-sbx-spawn exits non-zero for a non-numeric --ports value"
	failures=$((failures + 1))
fi

case "$spawn_output" in
*--ports*) echo "PASS: pj-sbx-spawn's invalid-'--ports' error mentions --ports" ;;
*) echo "FAIL: pj-sbx-spawn's invalid-'--ports' error mentions --ports (got: $spawn_output)"; failures=$((failures + 1)) ;;
esac

assert_no_worktree_created "pj-sbx-spawn creates no worktree for a non-numeric --ports value"

# --- --base list (issue 004) ---

run_spawn --base list

if [ "$spawn_rc" -eq 0 ]; then
	echo "PASS: pj-sbx-spawn --base list exits 0"
else
	echo "FAIL: pj-sbx-spawn --base list exits 0 (got exit $spawn_rc, output: $spawn_output)"
	failures=$((failures + 1))
fi

for expected_name in python3.12 python3.14 none; do
	case "$spawn_output" in
	*"$expected_name"*) echo "PASS: pj-sbx-spawn --base list includes '$expected_name'" ;;
	*) echo "FAIL: pj-sbx-spawn --base list includes '$expected_name' (got: $spawn_output)"; failures=$((failures + 1)) ;;
	esac
done

assert_no_worktree_created "pj-sbx-spawn --base list creates no worktree"

# --base list needs no task name at all -- run_spawn above already covered
# that (its only argument is --base list), but confirm explicitly that
# omitting a task name doesn't fall into the "usage: ..." error path.
case "$spawn_output" in
*usage:*) echo "FAIL: pj-sbx-spawn --base list does not require a task-name argument (got: $spawn_output)"; failures=$((failures + 1)) ;;
*) echo "PASS: pj-sbx-spawn --base list does not require a task-name argument" ;;
esac

# --- --base list picks up a new template file with no code change ---

fixture_template_name="__pj_sbx_spawn_test_fixture_template__"
touch "$fixture_templates_dir/$fixture_template_name"

run_spawn --base list

case "$spawn_output" in
*"$fixture_template_name"*) echo "PASS: pj-sbx-spawn --base list picks up a newly-added sandbox/templates/ file with no code change" ;;
*) echo "FAIL: pj-sbx-spawn --base list picks up a newly-added sandbox/templates/ file with no code change (got: $spawn_output)"; failures=$((failures + 1)) ;;
esac

# --- --help also picks up a new template file with no code change ---

run_spawn --help

case "$spawn_output" in
*"$fixture_template_name"*) echo "PASS: pj-sbx-spawn --help lists a newly-added sandbox/templates/ file with no code change" ;;
*) echo "FAIL: pj-sbx-spawn --help lists a newly-added sandbox/templates/ file with no code change (got: $spawn_output)"; failures=$((failures + 1)) ;;
esac

rm -f "$fixture_templates_dir/$fixture_template_name"

# --- local templates merge into --base list/--help, tagged (issue 009) ---

fixture_local_only_name="__pj_sbx_spawn_test_fixture_local_only__"
fixture_collision_name="__pj_sbx_spawn_test_fixture_collision__"

mkdir -p "$fixture_local_templates_dir"
touch "$fixture_local_templates_dir/$fixture_local_only_name"
touch "$fixture_templates_dir/$fixture_collision_name"
touch "$fixture_local_templates_dir/$fixture_collision_name"

run_spawn --base list

case "$spawn_output" in
*"$fixture_local_only_name (local)"*) echo "PASS: pj-sbx-spawn --base list tags a local-only template name '(local)'" ;;
*) echo "FAIL: pj-sbx-spawn --base list tags a local-only template name '(local)' (got: $spawn_output)"; failures=$((failures + 1)) ;;
esac

case "$spawn_output" in
*"$fixture_collision_name (local)"*) echo "PASS: pj-sbx-spawn --base list tags a name present in both dirs '(local)' (local wins)" ;;
*) echo "FAIL: pj-sbx-spawn --base list tags a name present in both dirs '(local)' (local wins) (got: $spawn_output)"; failures=$((failures + 1)) ;;
esac

run_spawn --help

case "$spawn_output" in
*"$fixture_local_only_name (local)"*) echo "PASS: pj-sbx-spawn --help tags a local-only template name '(local)'" ;;
*) echo "FAIL: pj-sbx-spawn --help tags a local-only template name '(local)' (got: $spawn_output)"; failures=$((failures + 1)) ;;
esac

rm -rf "$fixture_local_templates_dir"
rm -f "$fixture_templates_dir/$fixture_collision_name"

# --- a nonexistent local templates directory doesn't break --base list/--help ---

run_spawn --base list

if [ "$spawn_rc" -eq 0 ]; then
	echo "PASS: pj-sbx-spawn --base list exits 0 when local/sandbox/templates/ doesn't exist"
else
	echo "FAIL: pj-sbx-spawn --base list exits 0 when local/sandbox/templates/ doesn't exist (got exit $spawn_rc, output: $spawn_output)"
	failures=$((failures + 1))
fi

run_spawn --help

if [ "$spawn_rc" -eq 0 ]; then
	echo "PASS: pj-sbx-spawn --help exits 0 when local/sandbox/templates/ doesn't exist"
else
	echo "FAIL: pj-sbx-spawn --help exits 0 when local/sandbox/templates/ doesn't exist (got exit $spawn_rc, output: $spawn_output)"
	failures=$((failures + 1))
fi

# --- --help / -h (issue 007) ---

for help_flag in --help -h; do
	run_spawn "$help_flag"

	if [ "$spawn_rc" -eq 0 ]; then
		echo "PASS: pj-sbx-spawn $help_flag exits 0"
	else
		echo "FAIL: pj-sbx-spawn $help_flag exits 0 (got exit $spawn_rc, output: $spawn_output)"
		failures=$((failures + 1))
	fi

	case "$spawn_output" in
	*"pj-sbx-spawn"*"Usage: pj-sbx-spawn"*) echo "PASS: pj-sbx-spawn $help_flag prints its header comment as usage" ;;
	*) echo "FAIL: pj-sbx-spawn $help_flag prints its header comment as usage (got: $spawn_output)"; failures=$((failures + 1)) ;;
	esac

	case "$spawn_output" in
	*"--ports"*) echo "PASS: pj-sbx-spawn $help_flag documents --ports" ;;
	*) echo "FAIL: pj-sbx-spawn $help_flag documents --ports (got: $spawn_output)"; failures=$((failures + 1)) ;;
	esac

	case "$spawn_output" in
	*"--post-create"*) echo "PASS: pj-sbx-spawn $help_flag documents --post-create" ;;
	*) echo "FAIL: pj-sbx-spawn $help_flag documents --post-create (got: $spawn_output)"; failures=$((failures + 1)) ;;
	esac

	for expected_name in $(ls -1 "$DOTFILES_HOME/sandbox/templates"); do
		case "$spawn_output" in
		*"$expected_name"*) echo "PASS: pj-sbx-spawn $help_flag lists --base name '$expected_name'" ;;
		*) echo "FAIL: pj-sbx-spawn $help_flag lists --base name '$expected_name' (got: $spawn_output)"; failures=$((failures + 1)) ;;
		esac
	done

	assert_no_worktree_created "pj-sbx-spawn $help_flag creates no worktree"
done

# --help must win no matter where it appears among other flags/arguments.
run_spawn --help --base python3.12
if [ "$spawn_rc" -eq 0 ]; then
	echo "PASS: pj-sbx-spawn --help (first, with other flags present) exits 0"
else
	echo "FAIL: pj-sbx-spawn --help (first, with other flags present) exits 0 (got exit $spawn_rc)"
	failures=$((failures + 1))
fi
assert_no_worktree_created "pj-sbx-spawn --help (first, with other flags present) creates no worktree"

run_spawn some-task --base python3.12 --help
if [ "$spawn_rc" -eq 0 ]; then
	echo "PASS: pj-sbx-spawn --help (last, after task name and --base) exits 0"
else
	echo "FAIL: pj-sbx-spawn --help (last, after task name and --base) exits 0 (got exit $spawn_rc)"
	failures=$((failures + 1))
fi
assert_no_worktree_created "pj-sbx-spawn --help (last, after task name and --base) creates no worktree"

rm -rf "$fixture_repo" "$sandbox_worktree_root"

# --- getting as far as the worktree: start point and template defaults ---
#
# These need spawn to actually create its branch + worktree, so `limactl` is
# shadowed on PATH by a stub that answers every query with nothing and fails
# `start` with a distinctive exit code -- spawn stops right there, after the
# worktree exists and before anything would need a real VM (or ssh). Every
# repo lives under one fixture root because spawn puts each worktree beside
# its repo, as `<repo>-worktree-<task>`.

LIMA_START_RC=42
fixture_root="$(mktemp -d)"
fixture_root="$(cd -P "$fixture_root" && pwd)"
trap 'rm -rf "$fixture_root" "$fixture_templates_root"' EXIT

stub_bin="$fixture_root/stub-bin"
mkdir -p "$stub_bin"
cat > "$stub_bin/limactl" <<STUB
#!/bin/sh
[ "\${1:-}" = start ] && exit $LIMA_START_RC
exit 0
STUB
chmod +x "$stub_bin/limactl"

git_c() {
	git -c user.email=test@example.com -c user.name=test -c init.defaultBranch=main "$@"
}

# run_spawn_in REPO ARGS... -- like run_spawn, against REPO with the stub.
run_spawn_in() {
	spawn_repo="$1"
	shift
	if spawn_output="$(cd "$spawn_repo" && PATH="$stub_bin:$PATH" SANDBOX_WORKTREE_ROOT="$fixture_root/sandbox-root" "$SPAWN" "$@" 2>&1)"; then
		spawn_rc=0
	else
		spawn_rc=$?
	fi
}

# assert_reached_limactl MESSAGE -- the last run_spawn_in got past every
# check and worktree step, as far as the stubbed `limactl start`.
assert_reached_limactl() {
	if [ "$spawn_rc" = "$LIMA_START_RC" ]; then
		echo "PASS: $1"
	else
		echo "FAIL: $1 (exit $spawn_rc, output: $spawn_output)"
		failures=$((failures + 1))
	fi
}

# An origin whose default branch is main, a clone of it (so origin/HEAD ->
# origin/main is set the way `git clone` sets it) with a feature branch
# checked out, and then origin's main moving on after the clone.
git_c init -q --bare "$fixture_root/origin.git"
git_c clone -q "$fixture_root/origin.git" "$fixture_root/seed" 2>/dev/null
git_c -C "$fixture_root/seed" commit -q --allow-empty -m "main 1"
git_c -C "$fixture_root/seed" push -q origin main
git_c clone -q "$fixture_root/origin.git" "$fixture_root/repo"
repo="$fixture_root/repo"
git_c -C "$repo" checkout -q -b feature
git_c -C "$repo" commit -q --allow-empty -m "feature work"
git_c -C "$fixture_root/seed" commit -q --allow-empty -m "main 2"
git_c -C "$fixture_root/seed" push -q origin main

old_main="$(git -C "$repo" rev-parse main)"
origin_main="$(git -C "$fixture_root/seed" rev-parse main)"
feature_tip="$(git -C "$repo" rev-parse feature)"

# --- --from <ref> is honoured, and never fetches ---

run_spawn_in "$repo" from-task --template none --from feature
assert_reached_limactl "spawn --from gets as far as limactl start"
assert_eq "$feature_tip" "$(git -C "$repo" rev-parse from-task 2>/dev/null)" "spawn --from feature branches the task from feature"
assert_contains "$spawn_output" "from 'feature' (--from)" "spawn says which start point --from chose"
assert_eq "$old_main" "$(git -C "$repo" rev-parse main)" "spawn --from doesn't fetch the default branch"

# --- default start point: the default branch, refreshed, not the checkout ---

run_spawn_in "$repo" default-task --template none
assert_reached_limactl "spawn without --from gets as far as limactl start"
assert_eq "$origin_main" "$(git -C "$repo" rev-parse default-task 2>/dev/null)" \
	"spawn without --from branches from origin's main (fast-forwarded), not the checked-out feature branch"
assert_eq "$origin_main" "$(git -C "$repo" rev-parse main)" "spawn fast-forwards the local default branch from origin"
assert_eq "$feature_tip" "$(git -C "$repo" rev-parse HEAD)" "spawn leaves the host's checkout alone"
assert_contains "$spawn_output" "from 'main' (the repo's default branch" "spawn says it branched from the default branch"

# --- --from is ignored, with a note, for a branch that already exists ---

git -C "$repo" branch existing-task feature
run_spawn_in "$repo" existing-task --template none --from main
assert_contains "$spawn_output" "--from 'main' ignored" "spawn notes --from is ignored when the branch already exists"
assert_eq "$feature_tip" "$(git -C "$repo" rev-parse existing-task)" "spawn leaves an existing branch where it was despite --from"

# --- an unknown --from ref is refused before anything is created ---

run_spawn_in "$repo" bad-from-task --template none --from no-such-ref
assert_exit_code 1 "$spawn_rc" "spawn refuses a --from that isn't a commit"
assert_contains "$spawn_output" "no-such-ref" "spawn's bad --from error names the ref"
assert_not_ok "spawn creates no branch for a bad --from" git -C "$repo" rev-parse --verify --quiet refs/heads/bad-from-task

# --- default branch checked out on the host: no fast-forward, a warning ---

git_c -C "$fixture_root/seed" commit -q --allow-empty -m "main 3"
git_c -C "$fixture_root/seed" push -q origin main
git -C "$repo" checkout -q main
behind_main="$(git -C "$repo" rev-parse main)"
run_spawn_in "$repo" behind-task --template none
assert_reached_limactl "spawn carries on when the default branch can't be fast-forwarded"
assert_eq "$behind_main" "$(git -C "$repo" rev-parse behind-task 2>/dev/null)" "spawn branches from local main when it can't be fast-forwarded"
assert_contains "$spawn_output" "local 'main' is 1 commit(s) behind 'origin/main'" "spawn warns how far behind origin the local default branch is"
assert_eq "$behind_main" "$(git -C "$repo" rev-parse main)" "spawn doesn't move a checked-out default branch"
git -C "$repo" checkout -q feature

# --- fetch failure (no network, gone remote) is non-fatal ---

git -C "$repo" remote set-url origin "$fixture_root/no-such-remote.git"
run_spawn_in "$repo" offline-task --template none
assert_reached_limactl "spawn carries on when the fetch fails"
assert_eq "$(git -C "$repo" rev-parse main)" "$(git -C "$repo" rev-parse offline-task 2>/dev/null)" "spawn branches from local main when the fetch fails"

# --- no origin at all: falls back to HEAD ---

no_origin="$fixture_root/no-origin"
git_c init -q "$no_origin"
git_c -C "$no_origin" commit -q --allow-empty -m init
git_c -C "$no_origin" checkout -q -b topic
git_c -C "$no_origin" commit -q --allow-empty -m "topic work"
run_spawn_in "$no_origin" head-task --template none
assert_reached_limactl "spawn with no origin gets as far as limactl start"
assert_eq "$(git -C "$no_origin" rev-parse topic)" "$(git -C "$no_origin" rev-parse head-task 2>/dev/null)" "spawn with no origin branches from HEAD"
assert_contains "$spawn_output" "from HEAD (topic" "spawn says it fell back to HEAD"

# --- --template: the documented name, `list`, and bad values ---

run_spawn_in "$no_origin" --template list
assert_exit_code 0 "$spawn_rc" "spawn --template list exits 0"
assert_contains "$spawn_output" "python3.12" "spawn --template list lists the templates"

run_spawn_in "$no_origin" bogus-template-task --template bogus-name
assert_exit_code 1 "$spawn_rc" "spawn refuses an unrecognized --template"
assert_contains "$spawn_output" "unrecognized --template 'bogus-name'" "spawn's unrecognized-template error names the flag and value"

# --- .pj/sandbox-template: the per-repo default ---

mkdir -p "$no_origin/.pj"
printf 'none\n' > "$no_origin/.pj/sandbox-template"
run_spawn_in "$no_origin" file-task
assert_reached_limactl "spawn with no flag takes its template from .pj/sandbox-template"

printf '  bogus-from-file\n' > "$no_origin/.pj/sandbox-template"
run_spawn_in "$no_origin" flag-wins-task --template none
assert_reached_limactl "an explicit --template wins over .pj/sandbox-template"

run_spawn_in "$no_origin" bad-file-task
assert_exit_code 1 "$spawn_rc" "spawn refuses an unrecognized name from .pj/sandbox-template"
assert_contains "$spawn_output" "unrecognized template 'bogus-from-file' (from $no_origin/.pj/sandbox-template)" \
	"spawn's bad-name-from-file error names the file as the source"
assert_not_ok "spawn creates no branch for a bad name from .pj/sandbox-template" git -C "$no_origin" rev-parse --verify --quiet refs/heads/bad-file-task

# --- template names that could escape the templates directories are refused ---
#
# The name can come from a cloned repo's .pj/sandbox-template, and a template
# can copy host files into the guest or mount host paths. `..` and
# `../templates/none` both exist relative to the fixture templates directory,
# so these are refused for their shape, not for failing to resolve.

for traversal_name in ../../agents .. ../templates/none .hidden; do
	printf '%s\n' "$traversal_name" > "$no_origin/.pj/sandbox-template"
	run_spawn_in "$no_origin" traversal-task
	assert_exit_code 1 "$spawn_rc" "spawn refuses the template name '$traversal_name' from .pj/sandbox-template"
	assert_contains "$spawn_output" "invalid template name '$traversal_name'" \
		"spawn's error for '$traversal_name' says the template name is invalid"
	assert_contains "$spawn_output" "(from $no_origin/.pj/sandbox-template)" \
		"spawn's error for '$traversal_name' names the file it came from"
	assert_not_ok "spawn creates no branch for the template name '$traversal_name'" \
		git -C "$no_origin" rev-parse --verify --quiet refs/heads/traversal-task
done

run_spawn_in "$no_origin" traversal-task --template ../templates/none
assert_exit_code 1 "$spawn_rc" "spawn refuses a --template value containing '/'"
assert_contains "$spawn_output" "invalid template name '../templates/none' (from --template)" \
	"spawn's error names --template as the source"
rm -f "$no_origin/.pj/sandbox-template"

# --- a refused worktree path leaves no .worktree record behind ---

mkdir -p "$fixture_root/no-origin-worktree-stray-task"
run_spawn_in "$no_origin" stray-task --template none
assert_exit_code 1 "$spawn_rc" "spawn refuses a worktree path that exists but isn't a worktree"
assert_not_ok "a refused spawn writes no .worktree record" \
	test -e "$fixture_root/sandbox-root/no-origin/lima-configs/stray-task.worktree"

# --- credentials: withheld by default, forwarded only with --with-creds ---
#
# These run spawn to the end, so `limactl start` succeeds here, `ssh` saves the
# guest bootstrap it is piped instead of running it, and `gh` logs every call
# and answers `gh auth token` with a fake token. HOME and both ssh config files
# point into the fixture.

full_stub_bin="$fixture_root/full-stub-bin"
mkdir -p "$full_stub_bin" "$fixture_root/home"
fake_gh_token="ghp_fixture_token_not_real"
printf 'Host lima-fixture\n  Hostname 127.0.0.1\n' > "$fixture_root/lima-ssh-config"

cat > "$full_stub_bin/limactl" <<STUB
#!/bin/sh
[ "\${1:-}" = ls ] && echo "$fixture_root/lima-ssh-config"
exit 0
STUB
cat > "$full_stub_bin/ssh" <<STUB
#!/bin/sh
cat > "$fixture_root/bootstrap"
STUB
cat > "$full_stub_bin/gh" <<STUB
#!/bin/sh
printf '%s\n' "\$*" >> "$fixture_root/gh-calls"
[ "\$*" = "auth token" ] && echo "$fake_gh_token"
exit 0
STUB
chmod +x "$full_stub_bin/limactl" "$full_stub_bin/ssh" "$full_stub_bin/gh"

# run_spawn_full TASK ARGS... -- spawn TASK in no_origin all the way through.
run_spawn_full() {
	rm -f "$fixture_root/bootstrap" "$fixture_root/gh-calls"
	if spawn_output="$(cd "$no_origin" && PATH="$full_stub_bin:$PATH" HOME="$fixture_root/home" \
		AWS_PROFILE=fixture-aws-profile \
		SANDBOX_WORKTREE_ROOT="$fixture_root/sandbox-root" \
		SANDBOX_SSH_INCLUDE_FILE="$fixture_root/ssh-include" \
		SANDBOX_SSH_CONFIG_FILE="$fixture_root/ssh-config" \
		"$SPAWN" "$@" 2>&1)"; then
		spawn_rc=0
	else
		spawn_rc=$?
	fi
	vm_config_text="$(cat "$fixture_root/sandbox-root/no-origin/lima-configs/$1.yaml" 2>/dev/null || true)"
	bootstrap_text="$(cat "$fixture_root/bootstrap" 2>/dev/null || true)"
	gh_calls="$(cat "$fixture_root/gh-calls" 2>/dev/null || true)"
}

for creds_args in "" "--no-creds"; do
	label="spawn${creds_args:+ $creds_args}"
	run_spawn_full "creds-default${creds_args:+-legacy}-task" --template none $creds_args
	assert_exit_code 0 "$spawn_rc" "$label runs to the end against the stubs"
	assert_not_contains "$gh_calls" "auth token" "$label never calls 'gh auth token'"
	assert_contains "$bootstrap_text" "gh_token_in=''" "$label hands the guest bootstrap an empty gh token"
	assert_not_contains "$bootstrap_text" "$fake_gh_token" "$label puts no gh token anywhere in the guest bootstrap"
	assert_not_contains "$vm_config_text" 'location: "~/.config/gh"' "$label leaves the ~/.config/gh mount out of the Lima config"
	assert_not_contains "$vm_config_text" 'location: "~/.aws"' "$label leaves the ~/.aws mount out of the Lima config"
	assert_not_contains "$vm_config_text" "fixture-aws-profile" "$label doesn't pass AWS_PROFILE through"
done

run_spawn_full creds-opt-in-task --template none --with-creds
assert_exit_code 0 "$spawn_rc" "spawn --with-creds runs to the end against the stubs"
assert_contains "$gh_calls" "auth token" "spawn --with-creds asks gh for the host's token"
assert_contains "$bootstrap_text" "gh_token_in='$fake_gh_token'" "spawn --with-creds forwards the gh token to the guest bootstrap"
assert_contains "$vm_config_text" 'location: "~/.config/gh"' "spawn --with-creds mounts ~/.config/gh"
assert_contains "$vm_config_text" 'location: "~/.aws"' "spawn --with-creds mounts ~/.aws"
assert_contains "$vm_config_text" 'AWS_PROFILE: "fixture-aws-profile"' "spawn --with-creds passes AWS_PROFILE through"

rm -rf "$fixture_root" "$fixture_templates_root"
trap - EXIT

# No real VM boots here, so this checks the source: `limactl start` must pass
# a boot timeout well past Lima's 10-minute default. A first boot downloads the
# Claude Code and Copilot CLIs over npm, which took 8 minutes alone on a slow
# network, and when Lima gives up, spawn exits before writing the SSH entry.
if grep -qE '^limactl start .*--timeout 20m' "$SPAWN"; then
	echo "PASS: pj-sbx-spawn gives limactl start a 20-minute boot timeout"
else
	echo "FAIL: pj-sbx-spawn gives limactl start a 20-minute boot timeout"
	failures=$((failures + 1))
fi

echo "$failures failure(s)"
[ "$failures" -eq 0 ]
