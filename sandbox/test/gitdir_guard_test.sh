#!/bin/bash
# gitdir_guard_test.sh
#
# Tests for sandbox/lib/gitdir_guard.sh, the host-side integrity check over the
# one directory a sandbox VM can write to but shouldn't: the spawning repo's
# real git directory, mounted read-write so git works inside /workspace.
#
# Uses a real throwaway git repo under a tmpdir -- the manifest covers
# `worktrees/*/config.worktree`, which only exists once `git worktree add` has
# actually run. Never touches the real dotfiles repo or $HOME.
#
# The two assertions that matter most are the last pair: a normal commit (the
# work a sandbox exists to do) must verify clean, while a planted hook -- the
# actual host code-execution path -- must not.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
SANDBOX_DIR="$(cd -P "$TEST_DIR/.." && pwd)"
DOTFILES_HOME="$(cd -P "$SANDBOX_DIR/.." && pwd)"

. "$DOTFILES_HOME/test/assert.sh"
. "$SANDBOX_DIR/lib/gitdir_guard.sh"

fixture_root="$(mktemp -d)"
trap 'rm -rf "$fixture_root"' EXIT

repo_root="$fixture_root/repo"
mkdir -p "$repo_root"
git -C "$repo_root" init -q
git -C "$repo_root" -c user.email=test@example.com -c user.name=test commit -q --allow-empty -m init

gitdir="$repo_root/.git"
manifest="$fixture_root/manifest"

# verify_result GITDIR MANIFEST -> $out, $rc
verify_result() {
	if out="$(sandbox_gitdir_verify "$1" "$2" 2>&1)"; then
		rc=0
	else
		rc=$?
	fi
}

# --- manifest contents ---

manifest_output="$(sandbox_gitdir_manifest "$gitdir")"
assert_contains "$manifest_output" "  config" "the manifest covers the git config file"
assert_contains "$manifest_output" "hooks/" "the manifest covers the hooks directory"
assert_not_contains "$manifest_output" "objects/" "the manifest deliberately ignores the object store"
assert_not_contains "$manifest_output" "refs/" "the manifest deliberately ignores refs"

# --- a missing manifest is never treated as 'unchanged' ---

verify_result "$gitdir" "$fixture_root/never-recorded"
assert_exit_code 1 "$rc" "verifying against a manifest that was never recorded fails"
assert_contains "$out" "cannot verify" "a missing manifest says the sandbox cannot be verified"

# --- a recorded, untouched gitdir verifies clean ---

sandbox_gitdir_manifest_write "$gitdir" "$manifest"
verify_result "$gitdir" "$manifest"
assert_exit_code 0 "$rc" "an untouched git directory verifies clean"
assert_eq "" "$out" "a clean verification prints nothing"

# --- ordinary sandbox work must not trip the guard ---

git -C "$repo_root" -c user.email=test@example.com -c user.name=test commit -q --allow-empty -m "work done in the sandbox"
git -C "$repo_root" branch -q a-new-branch

verify_result "$gitdir" "$manifest"
assert_exit_code 0 "$rc" "committing and branching -- the work a sandbox exists to do -- verifies clean"

worktree_path="$fixture_root/a-worktree"
git -C "$repo_root" worktree add -q "$worktree_path" a-new-branch
verify_result "$gitdir" "$manifest"
assert_exit_code 0 "$rc" "adding a worktree verifies clean"

# --- the actual attack: a hook planted from inside the VM ---

printf '#!/bin/sh\necho pwned\n' > "$gitdir/hooks/post-commit"
chmod +x "$gitdir/hooks/post-commit"

verify_result "$gitdir" "$manifest"
assert_exit_code 1 "$rc" "a hook planted in the git directory fails verification"
assert_contains "$out" "APPEARED: hooks/post-commit" "the planted hook is named in the report"

rm -f "$gitdir/hooks/post-commit"
verify_result "$gitdir" "$manifest"
assert_exit_code 0 "$rc" "removing the planted hook restores a clean verification"

# --- config tampering (core.hooksPath, filter.*.clean, ext:: remotes) ---

git -C "$repo_root" config core.hooksPath /tmp/evil-hooks
verify_result "$gitdir" "$manifest"
assert_exit_code 1 "$rc" "a modified git config fails verification"
assert_contains "$out" "MODIFIED: config" "a modified config is reported as modified"

git -C "$repo_root" config --unset core.hooksPath
verify_result "$gitdir" "$manifest"
assert_exit_code 0 "$rc" "reverting the config change restores a clean verification"

# --- per-branch bookkeeping in config is not tampering ---
#
# Regression test: the guard used to hash config byte-for-byte, so VS Code
# writing branch.*.vscode-merge-base / github-pr-* on the host, or `git push -u`
# in the guest, made every teardown refuse without --force.

git -C "$repo_root" config branch.a-new-branch.remote origin
git -C "$repo_root" config branch.a-new-branch.merge refs/heads/a-new-branch
git -C "$repo_root" config branch.a-new-branch.vscode-merge-base origin/main
git -C "$repo_root" config --add branch.a-new-branch.github-pr-owner-number "owner#repo#1"
git -C "$repo_root" config branch.feature/with.dots.github-pr-base-branch "owner#repo#main"
git -C "$repo_root" config branch.a-new-branch.description "some notes"
verify_result "$gitdir" "$manifest"
assert_exit_code 0 "$rc" "upstream tracking and editor branch metadata verify clean"
assert_eq "" "$out" "branch bookkeeping produces no differences"

git -C "$repo_root" config --remove-section branch.a-new-branch
verify_result "$gitdir" "$manifest"
assert_exit_code 0 "$rc" "removing branch bookkeeping verifies clean too"

git -C "$repo_root" config branch.a-new-branch.remote 'ext::sh -c touch% /tmp/pwned'
verify_result "$gitdir" "$manifest"
assert_exit_code 1 "$rc" "a branch remote set to a URL rather than a remote name still fails verification"
assert_contains "$out" "MODIFIED: config" "the URL-valued branch remote is reported"
git -C "$repo_root" config --remove-section branch.a-new-branch

git -C "$repo_root" config branch.a-new-branch.pushremote '/some/other/repo'
verify_result "$gitdir" "$manifest"
assert_exit_code 1 "$rc" "a branch pushremote set to a path still fails verification"
git -C "$repo_root" config --remove-section branch.a-new-branch

git -C "$repo_root" config filter.evil.clean 'touch /tmp/pwned'
verify_result "$gitdir" "$manifest"
assert_exit_code 1 "$rc" "a filter command still fails verification alongside the branch filtering"
git -C "$repo_root" config --remove-section filter.evil

git -C "$repo_root" config remote.evil.url 'ext::sh -c touch% /tmp/pwned'
verify_result "$gitdir" "$manifest"
assert_exit_code 1 "$rc" "a new remote still fails verification"
git -C "$repo_root" config --remove-section remote.evil

cp "$gitdir/config" "$fixture_root/config.bak"
printf '[core\n\tbroken = \n' >> "$gitdir/config"
verify_result "$gitdir" "$manifest"
assert_exit_code 1 "$rc" "an unparseable config fails verification rather than reading as empty"
mv "$fixture_root/config.bak" "$gitdir/config"

verify_result "$gitdir" "$manifest"
assert_exit_code 0 "$rc" "the config is back to its recorded state"

# --- deleting a covered file is a change too ---

sample_hook="$(find "$gitdir/hooks" -type f -name '*.sample' | head -1)"
if [ -n "$sample_hook" ]; then
	mv "$sample_hook" "$fixture_root/stashed-sample"
	verify_result "$gitdir" "$manifest"
	assert_exit_code 1 "$rc" "deleting a covered hook file fails verification"
	assert_contains "$out" "REMOVED:" "a deleted hook file is reported as removed"
	mv "$fixture_root/stashed-sample" "$sample_hook"
fi

# --- per-worktree config overrides are covered too ---

worktree_gitdir="$(git -C "$worktree_path" rev-parse --git-dir)"
git -C "$worktree_path" config --worktree --unset-all nonexistent.key 2>/dev/null || true
printf '[filter "evil"]\n\tclean = touch /tmp/pwned\n' > "$worktree_gitdir/config.worktree"

sandbox_gitdir_manifest_write "$gitdir" "$fixture_root/manifest-with-worktree-config"
printf '[filter "evil"]\n\tclean = touch /tmp/pwned-differently\n' > "$worktree_gitdir/config.worktree"

verify_result "$gitdir" "$fixture_root/manifest-with-worktree-config"
assert_exit_code 1 "$rc" "a modified per-worktree config fails verification"
assert_contains "$out" "config.worktree" "the modified per-worktree config is named"

git -C "$repo_root" worktree remove --force "$worktree_path" 2>/dev/null || rm -rf "$worktree_path"

# --- a repo path containing a space ----------------------------------------
#
# Regression test for a false all-clear. Batching the hashing into one process
# means feeding it a list of paths, and with a newline-separated list xargs
# splits on whitespace: every hook path under a directory with a space in its
# name failed to hash, the manifest quietly contained only `config`, and
# verification then reported clean with a hook sitting right there. A check
# that says "clean" when it hasn't looked is worse than no check.

spaced_root="$fixture_root/dir with spaces/repo"
mkdir -p "$spaced_root"
git -C "$spaced_root" init -q
git -C "$spaced_root" -c user.email=test@example.com -c user.name=test commit -q --allow-empty -m init
spaced_gitdir="$spaced_root/.git"
spaced_manifest="$fixture_root/spaced-manifest"

spaced_output="$(sandbox_gitdir_manifest "$spaced_gitdir" 2>/dev/null)"
assert_contains "$spaced_output" "hooks/pre-commit.sample" "hooks under a path containing a space are actually hashed"

hook_lines="$(printf '%s\n' "$spaced_output" | grep -c '^[0-9a-f]\{64\}  hooks/' || true)"
assert_ok "every hook under a spaced path produced a real hash line" test "$hook_lines" -gt 5

sandbox_gitdir_manifest_write "$spaced_gitdir" "$spaced_manifest"
verify_result "$spaced_gitdir" "$spaced_manifest"
assert_exit_code 0 "$rc" "an untouched repo under a spaced path verifies clean"

printf '#!/bin/sh\necho pwned\n' > "$spaced_gitdir/hooks/post-commit"
verify_result "$spaced_gitdir" "$spaced_manifest"
assert_exit_code 1 "$rc" "a hook planted under a spaced path is still detected -- no false all-clear"
assert_contains "$out" "APPEARED: hooks/post-commit" "the planted hook is named even under a spaced path"
rm -f "$spaced_gitdir/hooks/post-commit"

# --- symlinked hooks ---------------------------------------------------------
#
# A hook that's a symlink into /workspace runs whatever the guest later writes
# there, so a planted or retargeted link is a change in its own right.

# The library's functions share sh's global scope, and `gitdir` is one of
# theirs: the spaced-path calls above left it pointing at that repo.
gitdir="$repo_root/.git"

sandbox_gitdir_manifest_write "$gitdir" "$manifest"
printf '#!/bin/sh\necho pwned\n' > "$fixture_root/evil.sh"
chmod +x "$fixture_root/evil.sh"
ln -s "$fixture_root/evil.sh" "$gitdir/hooks/post-checkout"
verify_result "$gitdir" "$manifest"
assert_exit_code 1 "$rc" "a symlinked hook planted in the git directory fails verification"
assert_contains "$out" "APPEARED: hooks/post-checkout" "the symlinked hook is named"

sandbox_gitdir_manifest_write "$gitdir" "$manifest"
ln -sf "$fixture_root/other.sh" "$gitdir/hooks/post-checkout"
verify_result "$gitdir" "$manifest"
assert_exit_code 1 "$rc" "retargeting a recorded symlinked hook fails verification"
assert_contains "$out" "MODIFIED: hooks/post-checkout" "the retargeted link is reported as modified"

ln -s "$fixture_root/nowhere" "$gitdir/hooks/pre-rebase"
verify_result "$gitdir" "$manifest"
assert_contains "$out" "APPEARED: hooks/pre-rebase" "a dangling symlinked hook is recorded too"
rm -f "$gitdir/hooks/post-checkout" "$gitdir/hooks/pre-rebase"

# --- a decoy hook can't stand in for a modified one -------------------------
#
# Each hook is named by its path under the gitdir, so a copy of the original
# somewhere else under hooks/ is its own entry, not a replacement.

printf '#!/bin/sh\necho original\n' > "$gitdir/hooks/pre-push"
sandbox_gitdir_manifest_write "$gitdir" "$manifest"
mkdir -p "$gitdir/hooks/zz"
cp "$gitdir/hooks/pre-push" "$gitdir/hooks/zz/pre-push"
printf '#!/bin/sh\necho pwned\n' > "$gitdir/hooks/pre-push"
verify_result "$gitdir" "$manifest"
assert_exit_code 1 "$rc" "a modified hook with an unmodified decoy in a subdirectory fails verification"
assert_contains "$out" "MODIFIED: hooks/pre-push" "the modified hook is named"
assert_contains "$out" "APPEARED: hooks/zz/pre-push" "and so is the decoy"
rm -rf "$gitdir/hooks/zz"

printf '#!/bin/sh\necho original\n' > "$gitdir/hooks/pre-push x"
verify_result "$gitdir" "$manifest"
assert_exit_code 1 "$rc" "a decoy whose name extends the hook's with a space doesn't mask it either"
assert_contains "$out" "MODIFIED: hooks/pre-push" "the modified hook is still named"
rm -f "$gitdir/hooks/pre-push x" "$gitdir/hooks/pre-push"

# --- the worktree's .git pointer ---------------------------------------------
#
# The worktree is /workspace, so the guest can rewrite its `.git` file to name
# a gitdir it built, whose config and hooks no manifest covers.

pointer_worktree="$fixture_root/repo-worktree-pointer"
git -C "$repo_root" worktree add -q -b pointer-task "$pointer_worktree"
sandbox_gitdir_manifest_write "$gitdir" "$manifest"

# pointer_result WORKTREE -> $out, $rc
pointer_result() {
	if out="$(sandbox_worktree_pointer_verify "$gitdir" "$1" 2>&1)"; then
		rc=0
	else
		rc=$?
	fi
}

pointer_result "$pointer_worktree"
assert_exit_code 0 "$rc" "an untouched worktree .git verifies${out:+: $out}"
verify_result_with_worktree() {
	if out="$(sandbox_gitdir_verify "$gitdir" "$manifest" "$pointer_worktree" 2>&1)"; then rc=0; else rc=$?; fi
}
verify_result_with_worktree
assert_exit_code 0 "$rc" "and so does the whole sandbox${out:+: $out}"

cp "$pointer_worktree/.git" "$fixture_root/dotgit.bak"
git init -q "$fixture_root/evil"
printf 'gitdir: %s\n' "$fixture_root/evil/.git" > "$pointer_worktree/.git"
pointer_result "$pointer_worktree"
assert_exit_code 1 "$rc" "a .git repointed at another gitdir fails"
assert_contains "$out" "REDIRECTED: $pointer_worktree/.git" "naming the .git file"
verify_result_with_worktree
assert_exit_code 1 "$rc" "and fails the sandbox's verification"
assert_contains "$out" "REDIRECTED:" "with the redirect in the report"

rm -f "$pointer_worktree/.git"
ln -s "$fixture_root/dotgit.bak" "$pointer_worktree/.git"
pointer_result "$pointer_worktree"
assert_exit_code 1 "$rc" "a .git that's a symlink fails, even to the right content"

rm -f "$pointer_worktree/.git"
mkdir "$pointer_worktree/.git"
pointer_result "$pointer_worktree"
assert_exit_code 1 "$rc" "a .git that's a directory fails"
rmdir "$pointer_worktree/.git"

cp "$fixture_root/dotgit.bak" "$pointer_worktree/.git"
pointer_admin="$(cd -P "$gitdir" && pwd -P)/worktrees/repo-worktree-pointer"
printf '%s\n' "$fixture_root/evil/.git" > "$pointer_admin/commondir"
pointer_result "$pointer_worktree"
assert_exit_code 1 "$rc" "a worktree whose commondir was repointed fails"
assert_contains "$out" "commondir" "naming the commondir"
printf '../..\n' > "$pointer_admin/commondir"

pointer_result "$pointer_worktree"
assert_exit_code 0 "$rc" "restoring the pointer and commondir verifies again${out:+: $out}"

# --- hardening the host's own git commands ---------------------------------

fsmonitor_marker="$fixture_root/fsmonitor-ran"
printf '#!/bin/sh\ntouch "%s"\nexit 1\n' "$fsmonitor_marker" > "$fixture_root/fsmonitor.sh"
chmod +x "$fixture_root/fsmonitor.sh"
git -C "$repo_root" config core.hooksPath /tmp/evil-hooks
git -C "$repo_root" config core.fsmonitor "$fixture_root/fsmonitor.sh"
git -C "$repo_root" status --porcelain >/dev/null 2>&1 || true
assert_ok "unhardened, git status runs a configured fsmonitor" test -e "$fsmonitor_marker"
rm -f "$fsmonitor_marker"
hardened="$(sandbox_host_git_harden && git -C "$repo_root" status --porcelain >/dev/null 2>&1 && git -C "$repo_root" config core.hooksPath)"
assert_not_ok "sandbox_host_git_harden keeps git status from running it" test -e "$fsmonitor_marker"
assert_eq "/dev/null" "$hardened" "and points core.hooksPath at /dev/null whatever the config says"
appended="$(
	export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.name GIT_CONFIG_VALUE_0=kept
	sandbox_host_git_harden && git -C "$repo_root" config user.name && echo "$GIT_CONFIG_COUNT"
)"
assert_eq "kept
3" "$appended" "and appends to config already in the environment rather than replacing it"
git -C "$repo_root" config --unset core.hooksPath
git -C "$repo_root" config --unset core.fsmonitor

assert_report
