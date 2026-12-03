# gitdir_guard.sh
#
# Integrity manifest for the one host directory a sandbox VM can write to that
# it has no business writing to: the spawning repo's real git directory.
#
# lima-template.yaml mounts that directory read-write, at its identical
# absolute host path, because a linked worktree's `.git` is a file containing
# `gitdir: <absolute host path>/worktrees/<name>` -- without the mount, every
# git command inside /workspace fails outright. It has to be writable, since
# commits made in the guest write objects and refs into that shared store.
#
# That makes it a host code-execution channel. Anything written to `hooks/`
# there runs on the *host*, as the host user, the next time a host-side git
# command touches the repo -- and `config` can redirect core.hooksPath, install
# a filter.*.clean/smudge command, or point a remote's url at an `ext::`
# transport, each of which also ends in host command execution. No legitimate
# agent activity touches hooks/, and committing, branching, fetching and merging
# write only to objects/ and refs/. The exception is config's per-branch
# bookkeeping (upstream tracking, editor metadata), which is written all the
# time and is filtered out before hashing -- see _sandbox_gitdir_config_sha.
#
# So rather than trying to make the mount read-only (which would break git) or
# relying on a guest-side rule (which an agent with root in the VM can simply
# remove), this records a hash manifest on the host at spawn time and re-checks
# it on the host later. The check runs entirely outside the guest's reach.
#
# Objects and refs growing is expected and deliberately not covered -- that's
# the work the sandbox exists to do.
#
# Meant to be sourced, not executed directly.

# _sandbox_gitdir_sha FILE
#
# Echoes a file's SHA-256, using whichever tool this platform ships:
# `shasum -a 256` on macOS, `sha256sum` on Linux. The host is macOS today, but
# this lib is also reachable from inside a guest, so it can't assume either.
_sandbox_gitdir_sha() {
	if command -v shasum >/dev/null 2>&1; then
		shasum -a 256 "$1" | awk '{print $1}'
	else
		sha256sum "$1" | awk '{print $1}'
	fi
}

# _sandbox_gitdir_sha_batch < NUL_SEPARATED_FILE_LIST
#
# Hashes every path on stdin in as few processes as possible, emitting the
# hashing tool's native `<sha>  <path>` lines.
#
# Batched rather than one call per file because this runs on every spawn,
# teardown and dispatch: a default hooks/ directory holds around fifteen
# .sample files, so a call per file spent fifteen process spawns per manifest.
#
# Input MUST be NUL-separated (`find -print0`), and `xargs -0` is not optional:
# with newline-separated input, xargs splits on whitespace, so a repo living
# under a path with a space in it (`~/My Repos/thing`) hashes nothing at all.
# The manifest then silently contains only `config`, and verification reports
# *clean* no matter what was planted in hooks/ -- a false all-clear from a
# check whose entire job is detecting tampering.
_sandbox_gitdir_sha_batch() {
	if command -v shasum >/dev/null 2>&1; then
		xargs -0 shasum -a 256
	else
		xargs -0 sha256sum
	fi
}

# _sandbox_gitdir_config_sha CONFIG_FILE
#
# Echoes the SHA-256 of CONFIG_FILE's *security-relevant* content, rather than
# of its raw bytes.
#
# Hashing the raw file made the guard fail on nearly every teardown for no
# reason: editors rewrite per-branch keys in the shared config constantly --
# VS Code's git and GitHub PR extensions set branch.<name>.vscode-merge-base
# and branch.<name>.github-pr-* on every checkout, and `git push -u` from
# inside the guest sets branch.<name>.remote/merge. A real repo's config was
# seen at 1,200+ lines, almost all of them exactly those keys. None of them can
# make git run anything, so they're filtered out before hashing:
#
#   branch.*.merge, branch.*.description, branch.*.vscode-*, branch.*.github-pr-*
#   branch.*.remote / pushremote -- only when the value is a plain remote name.
#     A URL there (`ext::sh -c ...`) is fetched from directly, so any value
#     containing `:` or `/` stays covered.
#
# Everything else -- core.*, filter.*, remote.*, include*, alias.*, and any
# branch.* key not listed above -- is hashed in file order, so adding,
# changing or removing it still fails verification.
#
# Parsed with `git config --file ... --list`, which only reads (nothing in a
# config file executes on read). If git can't parse the file at all, the raw
# bytes are hashed instead, so a malformed config registers as a change rather
# than as an empty -- and therefore matching -- view.
_sandbox_gitdir_config_sha() {
	if listing="$(git config --file "$1" --list 2>/dev/null)"; then
		printf '%s\n' "$listing" | awk '
			{
				eq = index($0, "=")
				if (eq > 0 && substr($0, 1, 7) == "branch.") {
					key = substr($0, 1, eq - 1)
					value = substr($0, eq + 1)
					n = split(key, parts, ".")
					var = parts[n]
					if (var == "merge" || var == "description" || var ~ /^vscode-/ || var ~ /^github-pr-/)
						next
					if ((var == "remote" || var == "pushremote") && value ~ /^[A-Za-z0-9._-]+$/)
						next
				}
				print
			}
		' | _sandbox_gitdir_sha_stdin
	else
		_sandbox_gitdir_sha "$1"
	fi
}

_sandbox_gitdir_sha_stdin() {
	if command -v shasum >/dev/null 2>&1; then
		shasum -a 256 | awk '{print $1}'
	else
		sha256sum | awk '{print $1}'
	fi
}

# _sandbox_gitdir_hex
#
# Hex-encodes stdin onto one line. Used for symlink targets and odd file names
# in the manifest, so whitespace or a newline in either can't split or forge a
# manifest line.
_sandbox_gitdir_hex() {
	od -An -v -tx1 | tr -d ' \n'
}

# Run by `find -exec sh -c` over every hooks/ entry that is neither a regular
# file nor a directory: symlinks (recorded with their hex-encoded target, so a
# new or retargeted link is a change) and anything stranger (fifos, sockets,
# devices). $1 is the gitdir prefix to strip, the rest are the entries. A
# separate script rather than a function because -exec can't call one.
_sandbox_gitdir_entry_script='
prefix=$1
shift
for entry do
	if [ -L "$entry" ]; then
		kind="symlink:$(printf "%s" "$(readlink "$entry")" | od -An -v -tx1 | tr -d " \n")"
	else
		kind=special
	fi
	rel=${entry#"$prefix"}
	case $rel in
		*"
"*) rel="hooks/(name with a newline:$(printf "%s" "$rel" | od -An -v -tx1 | tr -d " \n"))" ;;
	esac
	printf "%s  %s\n" "$kind" "$rel"
done'

# sandbox_gitdir_manifest GITDIR
#
# Prints the manifest for GITDIR: one `<sha256>  <relative path>` line per
# covered file, sorted by path so the output is stable across runs and
# filesystems.
#
# Covered: `config`, every non-directory entry under `hooks/` at any depth,
# and every per-worktree `config.worktree` (a worktree-scoped config override
# is just as good a place to hide a filter command as the main one). Hooks are
# named by their path relative to GITDIR, so a decoy `hooks/zz/pre-push` can't
# stand in for a modified `hooks/pre-push`. A symlinked hook is recorded as
# `symlink:<hex target>` rather than hashed through, so planting or
# retargeting a link is a change even when its target lives somewhere the
# guest can rewrite later; `hooks` itself being a symlink is recorded the same
# way, and its target is still walked. Both config kinds are hashed through
# _sandbox_gitdir_config_sha, not byte-for-byte. A file's *absence* is
# recorded too -- as an `absent` line -- so that deleting `config` registers as
# a change rather than as a shorter, quietly-matching manifest.
sandbox_gitdir_manifest() {
	gitdir="$1"
	file_list="$(mktemp)"
	hooks_list="$(mktemp)"

	{
		if [ -f "$gitdir/config" ]; then
			printf '%s  %s\n' "$(_sandbox_gitdir_config_sha "$gitdir/config")" config
		else
			printf 'absent  %s\n' config
		fi

		# The `|| true` on each find is load-bearing under `set -o pipefail`:
		# a find over a directory that doesn't exist yet (no `worktrees/` until
		# the first `git worktree add`) exits non-zero, which would otherwise
		# make this whole function report failure on a perfectly healthy repo.
		#
		# -H: follow `hooks` itself when it's a symlink (git does), but no
		# link below it -- those are recorded as links.
		if [ -L "$gitdir/hooks" ]; then
			printf 'symlink:%s  hooks\n' "$(printf '%s' "$(readlink "$gitdir/hooks")" | _sandbox_gitdir_hex)" >> "$hooks_list"
		fi
		if [ -d "$gitdir/hooks" ]; then
			{ find -H "$gitdir/hooks" -type f -print0 2>/dev/null || true; } > "$file_list"

			# The path is everything after the hashing tool's two-space
			# separator, not $2 or $NF, since a gitdir or hook name can
			# contain spaces. Stripping the gitdir prefix leaves it relative.
			if [ -s "$file_list" ]; then
				_sandbox_gitdir_sha_batch < "$file_list" |
					SANDBOX_GITDIR_PREFIX="$gitdir/" awk '{
						path = substr($0, index($0, "  ") + 2)
						prefix = ENVIRON["SANDBOX_GITDIR_PREFIX"]
						if (index(path, prefix) == 1)
							path = substr(path, length(prefix) + 1)
						print $1 "  " path
					}' >> "$hooks_list"
			fi

			{ find -H "$gitdir/hooks" ! -type d ! -type f -exec sh -c "$_sandbox_gitdir_entry_script" sh "$gitdir/" {} + 2>/dev/null || true; } >> "$hooks_list"
		fi
		if [ -s "$hooks_list" ]; then
			cat "$hooks_list"
		else
			printf 'absent  hooks/\n'
		fi

		# One process per file here, unlike hooks/ above, because each one is
		# normalized the same way as the main config -- with
		# extensions.worktreeConfig set, per-branch keys land here too. There's
		# one of these per worktree that has one, not fifteen.
		{ find "$gitdir/worktrees" -mindepth 2 -maxdepth 2 -name config.worktree -type f 2>/dev/null || true; } |
		while IFS= read -r worktree_config; do
			worktree_name="$(basename "$(dirname "$worktree_config")")"
			printf '%s  %s\n' "$(_sandbox_gitdir_config_sha "$worktree_config")" "worktrees/$worktree_name/config.worktree"
		done
	} | sort -k2

	rm -f "$file_list" "$hooks_list"
}

# sandbox_gitdir_manifest_write GITDIR MANIFEST_PATH
sandbox_gitdir_manifest_write() {
	mkdir -p "$(dirname "$2")"
	sandbox_gitdir_manifest "$1" > "$2"
}

# sandbox_worktree_pointer_verify REPO_GITDIR WORKTREE_PATH
#
# Checks that WORKTREE_PATH's `.git` still leads to the repo's own gitdir.
# /workspace is the worktree itself, so the guest can rewrite that `.git` file
# to name a gitdir it built -- with its own config and hooks, none of which the
# manifest covers -- and the next host-side git command in the worktree would
# run them. So `.git` must be a regular file reading exactly
# `gitdir: <REPO_GITDIR>/worktrees/<worktree basename>` (the physical path,
# which is what `git worktree add` writes, and the name it gives a worktree by
# default), that admin directory must be a real directory, and its `commondir`
# must still read `../..`, since rewriting that redirects config and hooks
# just the same.
#
# Prints one REDIRECTED line and returns 1 on the first problem; prints
# nothing and returns 0 when the chain is intact.
sandbox_worktree_pointer_verify() {
	pointer_file="$2/.git"
	pointer_gitdir="$(cd -P "$1" 2>/dev/null && pwd -P)" || {
		echo "REDIRECTED: can't resolve the repo's git directory $1"
		return 1
	}
	pointer_admin="$pointer_gitdir/worktrees/$(basename "$2")"
	pointer_expected="gitdir: $pointer_admin"

	if [ -L "$pointer_file" ] || [ ! -f "$pointer_file" ]; then
		echo "REDIRECTED: $pointer_file is not a regular file"
		return 1
	fi
	if [ "$(cat "$pointer_file")" != "$pointer_expected" ]; then
		echo "REDIRECTED: $pointer_file no longer reads '$pointer_expected'"
		return 1
	fi
	if [ -L "$pointer_admin" ] || [ ! -d "$pointer_admin" ] ||
		[ -L "$pointer_admin/commondir" ] || [ ! -f "$pointer_admin/commondir" ] ||
		[ "$(cat "$pointer_admin/commondir")" != "../.." ]; then
		echo "REDIRECTED: $pointer_admin/commondir no longer reads '../..'"
		return 1
	fi
}

# sandbox_host_git_harden
#
# Exports GIT_CONFIG_COUNT/KEY/VALUE entries setting core.fsmonitor to false
# and core.hooksPath to /dev/null, for every git command this process and its
# children run -- gh's own git calls included, which a `git -c` wrapper can't
# reach. Environment config outranks every config file, so nothing the guest
# writes into a config can start an fsmonitor daemon or a hook on the host.
# Appends to any entries already exported rather than replacing them.
sandbox_host_git_harden() {
	harden_n="${GIT_CONFIG_COUNT:-0}"
	case "$harden_n" in
		'' | *[!0-9]*) harden_n=0 ;;
	esac
	eval "GIT_CONFIG_KEY_$harden_n=core.fsmonitor GIT_CONFIG_VALUE_$harden_n="
	eval "export GIT_CONFIG_KEY_$harden_n GIT_CONFIG_VALUE_$harden_n"
	harden_n=$((harden_n + 1))
	eval "GIT_CONFIG_KEY_$harden_n=core.hooksPath GIT_CONFIG_VALUE_$harden_n=/dev/null"
	eval "export GIT_CONFIG_KEY_$harden_n GIT_CONFIG_VALUE_$harden_n"
	GIT_CONFIG_COUNT=$((harden_n + 1))
	export GIT_CONFIG_COUNT
}

# sandbox_gitdir_verify GITDIR MANIFEST_PATH [WORKTREE_PATH]
#
# Re-derives the manifest and compares it with the recorded one. Prints one
# human-readable line per difference (added / removed / modified, named by
# path) and returns non-zero if there were any; prints nothing and returns 0
# when they match. Given a WORKTREE_PATH that exists, also checks its `.git`
# pointer (sandbox_worktree_pointer_verify).
#
# Returns non-zero with an explanation if the manifest file itself is missing,
# rather than treating "nothing recorded" as "nothing changed" -- a sandbox
# spawned before this guard existed must not silently read as verified.
sandbox_gitdir_verify() {
	gitdir="$1"
	manifest_path="$2"
	verify_worktree="${3:-}"

	if [ ! -f "$manifest_path" ]; then
		echo "no integrity manifest recorded at $manifest_path -- cannot verify this sandbox"
		return 1
	fi

	current="$(mktemp)"
	sandbox_gitdir_manifest "$gitdir" > "$current"

	# One awk pass over both manifests, rather than comm plus a lookup per
	# path. Reported by name ("hooks/post-commit appeared") rather than as a
	# hash diff, because the path is the part a person acts on. Keyed on
	# everything after the two-space separator, not $2: a path with a space
	# in it would otherwise collide with its prefix.
	differences_text="$(awk '
		{ sep = index($0, "  "); hash = substr($0, 1, sep - 1); path = substr($0, sep + 2) }
		NR == FNR { recorded[path] = hash; next }
		{ current[path] = hash }
		END {
			for (path in current)
				if (!(path in recorded))
					print "APPEARED: " path
			for (path in recorded)
				if (!(path in current))
					print "REMOVED:  " path
			for (path in current)
				if ((path in recorded) && recorded[path] != current[path])
					print "MODIFIED: " path
		}
	' "$manifest_path" "$current" | sort)"

	rm -f "$current"

	if [ -n "$verify_worktree" ] && [ -d "$verify_worktree" ] &&
		! pointer_text="$(sandbox_worktree_pointer_verify "$gitdir" "$verify_worktree")"; then
		differences_text="${differences_text:+$differences_text
}$pointer_text"
	fi

	if [ -n "$differences_text" ]; then
		printf '%s\n' "$differences_text"
		differences=1
	else
		differences=0
	fi

	[ "$differences" -eq 0 ]
}
