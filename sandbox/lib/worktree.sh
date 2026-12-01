# worktree.sh
#
# Worktree create/attach/resume decision for `pj-sbx-spawn`
# (issue 003, amended by issue 010's end-to-end validation pass): the
# PRD's "teardown destroys the VM only" decision means a task's
# worktree/branch can already exist on disk at spawn time -- left behind
# by a prior `pj-sbx-teardown` -- and spawn must resume it
# rather than erroring out or trying to re-create it. Separately, a
# branch can exist with no worktree checked out for it (e.g. the worktree
# directory was removed by hand, or `git worktree remove` was run without
# deleting the branch), which needs attaching a new worktree to the
# existing branch rather than `-b` creating a duplicate. Meant to be
# sourced, not executed directly.

# sandbox_resolve_worktree_action REPO_ROOT WORKTREE_PATH BRANCH_NAME
#
# Prints "resume" if WORKTREE_PATH already exists and is a registered git
# worktree of REPO_ROOT per `git worktree list --porcelain` -- spawn should
# skip worktree/branch creation and start a fresh VM directly against it.
# Prints nothing and returns 1 if WORKTREE_PATH exists but isn't a worktree
# of this repo at all (e.g. a stray directory) -- spawn must refuse rather
# than silently reusing or corrupting it.
#
# Otherwise WORKTREE_PATH doesn't exist yet, so the decision hinges on
# BRANCH_NAME: prints "attach" if that branch already exists (e.g. its
# worktree was removed by hand while the branch survived) -- spawn should
# run `git worktree add` against the existing branch rather than trying to
# `-b` create it again. Prints "create" if BRANCH_NAME doesn't exist
# either -- spawn should run `git worktree add -b`.
sandbox_resolve_worktree_action() {
	repo_root="$1"
	worktree_path="$2"
	branch_name="$3"

	if [ -e "$worktree_path" ]; then
		if git -C "$repo_root" worktree list --porcelain | grep -qxF "worktree $worktree_path"; then
			echo "resume"
			return 0
		fi
		return 1
	fi

	if git -C "$repo_root" show-ref --verify --quiet "refs/heads/$branch_name"; then
		echo "attach"
		return 0
	fi

	echo "create"
	return 0
}

# sandbox_default_branch REPO_ROOT
#
# Prints the repo's default branch name (e.g. "main") as recorded by
# `refs/remotes/origin/HEAD` -- what `git clone` sets and `git remote set-head
# origin --auto` refreshes -- so `origin/HEAD -> origin/main` prints "main".
# Returns 1, printing nothing, when there's no origin or no origin/HEAD; the
# caller falls back to HEAD then.
#
# This is the start point for a brand-new task branch when `--from` isn't
# given. Branching from whatever the host happens to have checked out instead
# (a feature branch, or a long-stale main) produced task branches that were
# empty placeholders on top of unrelated work, which the autonomous loop then
# built a whole gh stack on.
sandbox_default_branch() {
	default_branch_ref="$(git -C "$1" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null)" || return 1
	default_branch_name="${default_branch_ref#refs/remotes/origin/}"
	if [ -z "$default_branch_name" ] || [ "$default_branch_name" = "$default_branch_ref" ]; then
		return 1
	fi
	echo "$default_branch_name"
}

# sandbox_refresh_default_branch REPO_ROOT BRANCH
#
# Best-effort refresh of the local BRANCH from origin before a task branch is
# created from it. Always returns 0: no network (or no credentials for the
# remote) must never stop a spawn, it just means branching from what's local.
#
# First tries `git fetch origin BRANCH:BRANCH`, which only ever fast-forwards
# -- git itself refuses when BRANCH is checked out in some worktree or has
# diverged, so no working tree or local-only commit is ever touched. When that
# fails, falls back to a plain `git fetch origin BRANCH` (updating only
# origin/BRANCH) and prints a one-line warning if local BRANCH is now behind
# it, naming the count, so the user can decide whether to update it on the
# host. GIT_TERMINAL_PROMPT=0 and a closed stdin keep an HTTPS remote that
# wants credentials from hanging the spawn on a prompt.
sandbox_refresh_default_branch() {
	refresh_repo="$1"
	refresh_branch="$2"

	if GIT_TERMINAL_PROMPT=0 git -C "$refresh_repo" fetch --quiet origin \
		"refs/heads/$refresh_branch:refs/heads/$refresh_branch" </dev/null >/dev/null 2>&1; then
		return 0
	fi

	GIT_TERMINAL_PROMPT=0 git -C "$refresh_repo" fetch --quiet origin "$refresh_branch" </dev/null >/dev/null 2>&1 || true

	if git -C "$refresh_repo" show-ref --verify --quiet "refs/heads/$refresh_branch" &&
		git -C "$refresh_repo" show-ref --verify --quiet "refs/remotes/origin/$refresh_branch"; then
		refresh_behind="$(git -C "$refresh_repo" rev-list --count "refs/heads/$refresh_branch..refs/remotes/origin/$refresh_branch" 2>/dev/null || echo 0)"
		if [ "$refresh_behind" -gt 0 ]; then
			echo "pj-sbx-spawn: warning: local '$refresh_branch' is $refresh_behind commit(s) behind 'origin/$refresh_branch' and couldn't be fast-forwarded (it's checked out in a worktree, or has diverged) -- update it on the host if you want the latest"
		fi
	fi
	return 0
}
