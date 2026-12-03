# worktree.sh
#
# Branch/worktree decisions for `pj-sbx-spawn`. Meant to be sourced, not
# executed directly.

# sandbox_resolve_worktree_action REPO_ROOT WORKTREE_PATH BRANCH_NAME
#
# Prints what spawn should do with a task's worktree:
#   resume  WORKTREE_PATH is already a worktree of this repo (teardown leaves
#           worktrees behind), so reuse it
#   attach  it doesn't exist but BRANCH_NAME does: `git worktree add` it
#   create  neither exists: `git worktree add -b`
# Prints nothing and returns 1 if WORKTREE_PATH exists but isn't a worktree of
# this repo; spawn refuses rather than reuse a stray directory.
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
# Prints the default branch per refs/remotes/origin/HEAD (e.g. "main"), the
# start point for a new task branch without --from. Returns 1 when there's no
# origin/HEAD. Not the host's checkout: a feature branch or stale main there
# gave task branches unrelated history to build on.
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
# Best-effort fast-forward of local BRANCH from origin; always returns 0, since
# being offline must never stop a spawn. `fetch origin BRANCH:BRANCH` refuses
# when BRANCH is checked out or has diverged, so no working tree or local commit
# is touched; then it fetches origin/BRANCH alone and warns if local is behind.
# GIT_TERMINAL_PROMPT=0 and a closed stdin keep a credential prompt from
# hanging the spawn.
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
