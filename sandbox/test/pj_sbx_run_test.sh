#!/bin/bash
# pj_sbx_run_test.sh
#
# Tests for bin/pj-sbx-run, the host-side dispatcher.
#
# Its own logic is small -- verify, dispatch into a guest tmux session, verify
# again -- but the ordering is the entire point, so that's what's asserted
# here: it must refuse to dispatch to a sandbox that already fails its
# integrity check, and it must re-check afterwards *regardless of how the loop
# exited*, because a run that crashed is exactly when you most want to know
# what it touched. A detach leaves the loop running, so it checks then too.
#
# `ssh` is shadowed by a stub on PATH, so no VM is contacted and the guest side
# can be made to succeed, fail, tamper, lack tmux, or still be running on
# demand.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
SANDBOX_DIR="$(cd -P "$TEST_DIR/.." && pwd)"
DOTFILES_HOME="$(cd -P "$SANDBOX_DIR/.." && pwd)"

. "$DOTFILES_HOME/test/assert.sh"
. "$SANDBOX_DIR/lib/gitdir_guard.sh"

SBX_RUN="$DOTFILES_HOME/bin/pj-sbx-run"

fixture_root="$(mktemp -d)"
trap 'rm -rf "$fixture_root"' EXIT

repo_root="$fixture_root/myrepo"
mkdir -p "$repo_root"
git -C "$repo_root" init -q
git -C "$repo_root" -c user.email=t@e.com -c user.name=t commit -q --allow-empty -m init
gitdir="$repo_root/.git"

sandbox_root="$fixture_root/sandboxes"
mkdir -p "$sandbox_root/myrepo/lima-configs"
manifest="$sandbox_root/myrepo/lima-configs/some-task.gitdir-manifest"

stub_bin="$fixture_root/stub-bin"
mkdir -p "$stub_bin"

# A stub ssh. pj-sbx-run makes three kinds of call, told apart by the remote
# command: the pre-dispatch probe (is there tmux, is a loop running), the
# interactive dispatch or re-attach, and the post-attach check (did the loop
# finish, and with what status). The probe answers $STUB_TMUX (idle, running or
# no-tmux); the post-attach check answers per $STUB_AFTER (finished, with
# $STUB_LOOP_STATUS; running; gone). The dispatch records what it was handed,
# can tamper with the host git directory the way a misbehaving guest would, and
# exits $STUB_SSH_STATUS -- which, through tmux, is not the loop's status.
cat > "$stub_bin/ssh" <<STUB
#!/bin/sh
for remote_cmd in "\$@"; do :; done
printf '%s\n' "\$remote_cmd" >> "$fixture_root/ssh-calls"
case "\$remote_cmd" in
	*'command -v tmux'*)
		[ -n "\${STUB_PROBE_FAIL:-}" ] && exit 255
		printf '%s\n' "\${STUB_TMUX:-idle}"
		exit 0
		;;
	*'kill-session'*)
		printf '%s' "\$remote_cmd" > "$fixture_root/ssh-after-cmd"
		[ -n "\${STUB_AFTER_FAIL:-}" ] && exit 255
		case "\${STUB_AFTER:-finished}" in
			finished) printf 'exited %s\n' "\${STUB_LOOP_STATUS:-0}" ;;
			*) printf '%s\n' "\$STUB_AFTER" ;;
		esac
		exit 0
		;;
esac
printf '%s\n' "\$*" > "$fixture_root/ssh-invocation"
printf '%s' "\$remote_cmd" > "$fixture_root/ssh-remote-cmd"
[ -n "\${STUB_SSH_TAMPER:-}" ] && printf '#!/bin/sh\nexit 0\n' > "$gitdir/hooks/pre-push"
exit "\${STUB_SSH_STATUS:-0}"
STUB
chmod +x "$stub_bin/ssh"

# run_sbx_run [NAME=VALUE...] ARGS... -- leading NAME=VALUE words are exported
# for this one run only, inside the command substitution's subshell. A
# `NAME=VALUE run_sbx_run` prefix would do the same in bash, but POSIX sh keeps
# a prefix assignment to a function call set for the rest of the script.
run_sbx_run() {
	rm -f "$fixture_root/ssh-calls" "$fixture_root/ssh-invocation" \
		"$fixture_root/ssh-remote-cmd" "$fixture_root/ssh-after-cmd"
	if out="$(
		while [ $# -gt 0 ]; do
			case "$1" in
				(STUB_*=*) export "$1"; shift ;;
				(*) break ;;
			esac
		done
		cd "$repo_root" && PATH="$stub_bin:$PATH" \
		SANDBOX_WORKTREE_ROOT="$sandbox_root" NO_COLOR=1 \
		"$SBX_RUN" "$@" 2>&1)"; then
		rc=0
	else
		rc=$?
	fi
}

# count_of TEXT NEEDLE -- how many lines of TEXT contain NEEDLE.
count_of() {
	printf '%s\n' "$1" | grep -cF -- "$2" || true
}

# --- the guest side, replayed ---

# ssh hands the guest a single string for its shell to re-split; that shell
# hands tmux its shell command as one argument, which tmux re-splits again. So
# what matters is the argument vector pj-run-issues ends up with after both
# hops, not how either string looks. These replay the recorded remote command
# through a real sh with stub tmux and pj-run-issues on PATH, the guest's
# status file redirected into the fixture.
remote_bin="$fixture_root/remote-bin"
mkdir -p "$remote_bin"
cat > "$remote_bin/pj-run-issues" <<'STUB'
#!/bin/sh
for arg in "$@"; do printf '[%s]\n' "$arg"; done
exit "${STUB_LOOP_EXIT:-0}"
STUB
cat > "$remote_bin/tmux" <<STUB
#!/bin/sh
printf '%s\n' "\$*" > "$fixture_root/tmux-argv"
for tmux_cmd in "\$@"; do :; done
printf '%s' "\$tmux_cmd" > "$fixture_root/tmux-cmd"
STUB
chmod +x "$remote_bin/pj-run-issues" "$remote_bin/tmux"

guest_status="$fixture_root/guest-status"

# in_fixture CMD -- CMD with the guest's status file pointed into the fixture.
in_fixture() {
	printf '%s' "${1//\/tmp\/pj-run-issues.status/$guest_status}"
}

# tmux_shell_cmd -- the shell command tmux was handed, after the guest's login
# shell has unquoted the ssh string.
tmux_shell_cmd() {
	rm -f "$fixture_root/tmux-cmd"
	PATH="$remote_bin:$PATH" sh -c "$(in_fixture "$(cat "$fixture_root/ssh-remote-cmd")")" </dev/null || true
	cat "$fixture_root/tmux-cmd" 2>/dev/null || true
}

# remote_argv -- the arguments pj-run-issues receives once tmux has run its
# shell command, with the `cd` prefix dropped (there's no /workspace here).
remote_argv() {
	cmd="$(tmux_shell_cmd)"
	{ PATH="$remote_bin:$PATH" sh -c "$(in_fixture "${cmd#*&& }")" </dev/null || true; } | grep '^\[' || true
}

# --- argument handling ---

run_sbx_run --help
assert_exit_code 0 "$rc" "pj-sbx-run --help exits 0"
assert_contains "$out" "Usage: pj-sbx-run" "pj-sbx-run --help prints its header comment as usage"
assert_contains "$out" "--test-cmd" "--help names --test-cmd among the pass-through arguments"
assert_contains "$out" "re-attach" "--help explains re-attaching to a running loop"
assert_not_contains "$out" "--test-dir" "--help no longer mentions --test-dir"
assert_not_ok "the script's own header no longer mentions --test-dir" grep -q -- '--test-dir' "$SBX_RUN"

run_sbx_run
assert_exit_code 1 "$rc" "pj-sbx-run with no task name exits 1"

# --- refuses to dispatch to an already-failing sandbox ---

run_sbx_run some-task
assert_exit_code 1 "$rc" "refuses to dispatch when there's no recorded manifest to verify against"
assert_not_ok "nothing was sent over ssh at all" test -f "$fixture_root/ssh-calls"

sandbox_gitdir_manifest_write "$gitdir" "$manifest"
printf '#!/bin/sh\nexit 0\n' > "$gitdir/hooks/post-commit"

run_sbx_run some-task
assert_exit_code 1 "$rc" "refuses to dispatch to a sandbox that already fails its integrity check"
assert_contains "$out" "refusing to dispatch" "the pre-dispatch refusal says so"
assert_not_ok "still nothing sent over ssh" test -f "$fixture_root/ssh-calls"

rm -f "$gitdir/hooks/post-commit"

run_sbx_run STUB_PROBE_FAIL=1 some-task --max-issues 2
assert_exit_code 255 "$rc" "an unreachable sandbox exits with ssh's status"
assert_contains "$out" "nothing was dispatched" "an unreachable sandbox says nothing was dispatched"
assert_not_ok "nothing was dispatched when the probe failed" test -f "$fixture_root/ssh-invocation"

# --- a new loop starts in a named tmux session ---

run_sbx_run some-task --max-issues 2
assert_exit_code 0 "$rc" "a clean run exits 0"
invocation="$(cat "$fixture_root/ssh-invocation")"
assert_contains "$invocation" "-t some-task" "ssh is pointed, with a tty, at the slug spawn wrote a Host entry for"
assert_contains "$invocation" "tmux new-session -A -s 'pj-run-issues'" "the loop starts in the named tmux session"
assert_contains "$invocation" "rm -f '/tmp/pj-run-issues.status' && " "a stale status file is cleared before a new loop starts"
assert_contains "$out" "dispatching the issue loop" "a new loop says it's being dispatched"
tmux_cmd="$(tmux_shell_cmd)"
assert_eq "new-session -A -s pj-run-issues $tmux_cmd" "$(cat "$fixture_root/tmux-argv")" \
	"tmux gets the loop as one shell-command argument"
assert_contains "$tmux_cmd" "cd '/workspace' && " "the loop lands in /workspace by default"
assert_contains "$tmux_cmd" "pj-run-issues --max-issues 2;" "arguments are passed through to pj-run-issues"
assert_eq "$(printf '[--max-issues]\n[2]')" "$(remote_argv)" "the arguments reach pj-run-issues through tmux"
assert_eq "2" "$(count_of "$out" "is clean")" "a finished run verifies before dispatch and after"

# --- the loop's exit status survives tmux ---

rm -f "$guest_status"
(export STUB_LOOP_EXIT=5; remote_argv) >/dev/null || true
assert_eq "5" "$(cat "$guest_status" 2>/dev/null)" "tmux's shell command records the loop's exit status in the guest"

run_sbx_run STUB_LOOP_STATUS=3 some-task
assert_exit_code 3 "$rc" "a failing loop's exit status is read back from the guest and passed through"
assert_contains "$out" "loop exited 3" "the failing status is reported"
assert_contains "$(cat "$fixture_root/ssh-after-cmd")" "/tmp/pj-run-issues.status" \
	"the status is read back from the same file the session writes"

run_sbx_run STUB_SSH_STATUS=1 STUB_LOOP_STATUS=0 some-task
assert_exit_code 0 "$rc" "the attach's own exit status is not mistaken for the loop's"

# --- --project-dir ---

# pj-run-issues takes the directory it's run from as the project, so a monorepo
# package with its own issues/ is only reachable from the host if this can aim
# the loop somewhere other than the worktree root.
run_sbx_run some-task --project-dir app --max-issues 2
assert_exit_code 0 "$rc" "--project-dir runs"
tmux_cmd="$(tmux_shell_cmd)"
assert_contains "$tmux_cmd" "cd '/workspace/app'" "a relative --project-dir is resolved under /workspace"
assert_eq "$(printf '[--max-issues]\n[2]')" "$(remote_argv)" "the remaining arguments still reach pj-run-issues"
assert_not_contains "$tmux_cmd" "--project-dir" "--project-dir is consumed here, not passed on to a command that would reject it"

run_sbx_run some-task --project-dir /elsewhere
assert_contains "$(tmux_shell_cmd)" "cd '/elsewhere'" "an absolute --project-dir is used as given"

# cd_target SHELL_CMD -- the directory SHELL_CMD's leading `cd WORD &&` would
# change into, as a real sh parses WORD.
cd_target() {
	cd_word="${1%% && *}"
	sh -c "printf '%s' ${cd_word#cd }"
}

awkward_dir="/work space/it's \$HOME"

run_sbx_run some-task --project-dir "$awkward_dir" --max-issues 2
assert_exit_code 0 "$rc" "a --project-dir with a quote in it runs"
tmux_cmd="$(tmux_shell_cmd)"
assert_eq "$awkward_dir" "$(cd_target "$tmux_cmd")" \
	"a --project-dir containing a single quote, a space and \$ reaches the guest's cd literally"
assert_eq "$(printf '[--max-issues]\n[2]')" "$(remote_argv)" \
	"the arguments after a quoted --project-dir still reach pj-run-issues"

run_sbx_run STUB_TMUX=no-tmux some-task --project-dir "$awkward_dir"
assert_eq "$awkward_dir" "$(cd_target "$(cat "$fixture_root/ssh-remote-cmd")")" \
	"the no-tmux fallback quotes a --project-dir containing a single quote too"

run_sbx_run some-task --project-dir
assert_exit_code 1 "$rc" "--project-dir with no value is refused"
assert_contains "$out" "needs a directory" "the refusal says what --project-dir wants"

# --- arguments survive both hops: the remote shell, then tmux's ---

run_sbx_run some-task --test-cmd 'make -C backend test'
assert_exit_code 0 "$rc" "a multi-word --test-cmd runs"
assert_eq "$(printf '[--test-cmd]\n[make -C backend test]')" "$(remote_argv)" \
	"a multi-word --test-cmd reaches pj-run-issues as a single argument"

run_sbx_run some-task --test-cmd "sh -c 'make test'"
assert_eq "$(printf "[--test-cmd]\n[sh -c 'make test']")" "$(remote_argv)" \
	"an argument containing single quotes survives both hops unmangled"

run_sbx_run some-task --test-cmd 'echo $HOME `id` $(id)'
assert_eq "$(printf '[--test-cmd]\n[echo $HOME `id` $(id)]')" "$(remote_argv)" \
	"an argument containing \$ reaches the far end literally, unexpanded"

run_sbx_run some-task --project-dir app --no-review --max-issues 3
assert_eq "$(printf '[--no-review]\n[--max-issues]\n[3]')" "$(remote_argv)" \
	"single-word arguments still forward as separate words, without --project-dir"
assert_contains "$(tmux_shell_cmd)" "pj-run-issues --no-review --max-issues 3;" \
	"single-word arguments are forwarded unquoted"

# --- re-running while a loop is running re-attaches ---

run_sbx_run STUB_TMUX=running some-task
assert_exit_code 0 "$rc" "re-attaching to a loop that then finishes cleanly exits 0"
invocation="$(cat "$fixture_root/ssh-invocation")"
assert_contains "$invocation" "-t some-task tmux attach-session -t '=pj-run-issues'" "re-attaches to the running session"
assert_not_contains "$invocation" "new-session" "does not start a second loop"
assert_contains "$out" "re-attaching" "says it's re-attaching"
assert_not_contains "$out" "ignored" "no arguments, nothing to say was ignored"

run_sbx_run STUB_TMUX=running some-task --max-issues 2
assert_contains "$out" "the arguments given are ignored" "arguments given while a loop is running are said to be ignored"
assert_not_contains "$(cat "$fixture_root/ssh-invocation")" "max-issues" "and aren't sent anywhere"

run_sbx_run STUB_TMUX=running STUB_LOOP_STATUS=4 some-task
assert_exit_code 4 "$rc" "a re-attached loop's exit status is passed through once it finishes"

# --- detached (or the connection dropped) with the loop still running ---

run_sbx_run STUB_AFTER=running some-task --max-issues 2
assert_exit_code 0 "$rc" "detaching from a still-running loop exits 0"
assert_contains "$out" "still running" "says the loop is still running"
assert_contains "$out" "pj-sbx-run some-task" "says how to re-attach"
assert_contains "$out" "pj-sbx-teardown also verifies" "says teardown verifies too"
assert_contains "$out" "mid-run" "says the check is a mid-run one"
assert_eq "2" "$(count_of "$out" "is clean")" "verifies mid-run, not only before dispatch"

run_sbx_run STUB_AFTER=running STUB_SSH_TAMPER=1 some-task
assert_exit_code 1 "$rc" "tampering found by the mid-run check fails the command"
assert_contains "$out" "wrote to the host's git directory" "the mid-run check reports what happened"
rm -f "$gitdir/hooks/pre-push"

run_sbx_run STUB_AFTER=gone some-task
assert_exit_code 1 "$rc" "a session that vanished without a status exits non-zero"
assert_contains "$out" "without recording an exit status" "says the status is unknown"
assert_eq "2" "$(count_of "$out" "is clean")" "and still verifies"

run_sbx_run STUB_AFTER_FAIL=1 some-task
assert_exit_code 255 "$rc" "losing the sandbox after the attach exits with ssh's status"
assert_contains "$out" "may still be running" "says the loop may still be running"
assert_eq "2" "$(count_of "$out" "is clean")" "and still verifies"

# --- a guest without tmux falls back to plain ssh ---

run_sbx_run STUB_TMUX=no-tmux some-task --test-cmd 'make -C backend test'
assert_exit_code 0 "$rc" "a no-tmux guest still runs the loop"
assert_contains "$out" "no tmux in 'some-task'" "the fallback says why"
remote_cmd="$(cat "$fixture_root/ssh-remote-cmd")"
assert_contains "$remote_cmd" "cd '/workspace' && pj-run-issues --test-cmd" "the fallback runs the loop directly over ssh"
assert_not_contains "$remote_cmd" "tmux" "the fallback doesn't touch tmux"
assert_not_ok "the fallback doesn't ask about a tmux session afterwards" test -f "$fixture_root/ssh-after-cmd"
assert_eq "$(printf '[--test-cmd]\n[make -C backend test]')" \
	"$(PATH="$remote_bin:$PATH" sh -c "${remote_cmd#*&& }")" \
	"the fallback still quotes arguments for the one remote shell"

run_sbx_run STUB_TMUX=no-tmux STUB_SSH_STATUS=3 some-task
assert_exit_code 3 "$rc" "the fallback passes the loop's exit status through"
assert_contains "$out" "loop exited 3" "the fallback reports the status"

# --- the post-run check runs even when the loop failed ---

run_sbx_run STUB_LOOP_STATUS=3 STUB_SSH_TAMPER=1 some-task
assert_exit_code 1 "$rc" "tampering detected after a failed run wins over the loop's own exit status"
assert_contains "$out" "wrote to the host's git directory" "the post-run check reports what happened"
assert_contains "$out" "until you have looked" "the post-run failure warns against running git on the host"
rm -f "$gitdir/hooks/pre-push"

run_sbx_run STUB_TMUX=no-tmux STUB_SSH_STATUS=3 STUB_SSH_TAMPER=1 some-task
assert_exit_code 1 "$rc" "the fallback checks after a failed run too"
rm -f "$gitdir/hooks/pre-push"

# --- and when the loop succeeded ---

run_sbx_run STUB_SSH_TAMPER=1 some-task
assert_exit_code 1 "$rc" "tampering during an otherwise successful run still fails the command"
assert_contains "$out" "wrote to the host's git directory" "a successful loop does not exempt the sandbox from the check"
rm -f "$gitdir/hooks/pre-push"

assert_report
