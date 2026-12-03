# task.sh
#
# Task-name -> resource-name logic for the sandbox commands: the Lima instance
# slug, port allocation, the per-task Lima config, and where a task's files
# live. Port allocation needs vm.sh. Meant to be sourced, not executed directly.

# sandbox_instance_name TASK_NAME
#
# Echoes TASK_NAME as a Lima-valid instance name
# (^[A-Za-z0-9]+(?:[._-][A-Za-z0-9]+)*$): lowercased, each run of other
# characters collapsed to '-', separators trimmed from both ends. The same slug
# names the task's branch, worktree and VM.
sandbox_instance_name() {
	task_name="$1"

	slug="$(echo "$task_name" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"

	if [ -z "$slug" ]; then
		slug="sandbox-task"
	fi

	echo "$slug"
}

# Ranges are read at call time, so tests can override them after sourcing.
SANDBOX_SSH_PORT_MIN="${SANDBOX_SSH_PORT_MIN:-60022}"
SANDBOX_SSH_PORT_MAX="${SANDBOX_SSH_PORT_MAX:-60099}"
SANDBOX_FORWARD_PORT_SCAN_MAX="${SANDBOX_FORWARD_PORT_SCAN_MAX:-65535}"

# sandbox_host_port_free PORT
#
# True if PORT can be bound on 127.0.0.1 right now. Needed on top of
# sandbox_vm_host_ports because a requested guest port is as likely to be taken
# by an unrelated host process (a local Postgres on 5432) as by a sandbox. A
# function of its own so tests can shadow it.
sandbox_host_port_free() {
	port="$1"
	python3 -c "
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
try:
    s.bind(('127.0.0.1', $port))
except OSError:
    raise SystemExit(1)
finally:
    s.close()
" 2>/dev/null
}

# sandbox_port_lock_dir
#
# Echoes the directory holding in-flight port claims: one "<port>.lock"
# directory per port a spawn has picked but whose Lima instance doesn't exist
# yet, so Lima can't report the port as used.
sandbox_port_lock_dir() {
	echo "${SANDBOX_PORT_LOCK_DIR:-${SANDBOX_WORKTREE_ROOT:-$HOME/.sandbox-worktrees}/.ports}"
}

# sandbox_port_lock_held LOCK
#
# True if LOCK (a "<port>.lock" directory) belongs to a live process. A lock
# with no pid yet is treated as held: its owner is between creating it and
# writing the pid.
sandbox_port_lock_held() {
	[ -d "$1" ] || return 1
	lock_pid="$(cat "$1/pid" 2>/dev/null || true)"
	[ -n "$lock_pid" ] || return 0
	kill -0 "$lock_pid" 2>/dev/null
}

# sandbox_claim_port PORT
#
# Atomically claims PORT for this process ($$, which a command substitution
# shares with its parent script) by creating its lock directory: mkdir either
# creates it or fails, so two spawns can't both win. A lock whose pid is no
# longer running is reclaimed: renamed aside (also atomic, so only one
# reclaimer gets it), then the claim is retried once. Returns 1 if PORT is
# held.
sandbox_claim_port() {
	lock_dir="$(sandbox_port_lock_dir)"
	lock="$lock_dir/$1.lock"
	mkdir -p "$lock_dir"

	if ! mkdir "$lock" 2>/dev/null; then
		sandbox_port_lock_held "$lock" && return 1
		stale="$lock.stale.$$"
		mv "$lock" "$stale" 2>/dev/null || return 1
		rm -rf "$stale"
		mkdir "$lock" 2>/dev/null || return 1
	fi

	echo "$$" > "$lock/pid"
}

# sandbox_release_port PORT
#
# Removes PORT's lock if this process ($$) holds it. A no-op for an empty PORT
# or another process's lock.
sandbox_release_port() {
	[ -n "${1:-}" ] || return 0
	lock="$(sandbox_port_lock_dir)/$1.lock"
	[ "$(cat "$lock/pid" 2>/dev/null || true)" = "$$" ] || return 0
	rm -rf "$lock"
}

# sandbox_claimed_ports
#
# Prints every port with a live lock, one per line.
sandbox_claimed_ports() {
	for lock in "$(sandbox_port_lock_dir)"/*.lock; do
		sandbox_port_lock_held "$lock" || continue
		basename "$lock" .lock
	done
}

# sandbox_allocate_port
#
# Claims and prints the first port in [$SANDBOX_SSH_PORT_MIN,
# $SANDBOX_SSH_PORT_MAX] that no Lima instance uses, no other spawn holds a
# claim on (sandbox_claim_port), and can be bound right now. The caller
# releases the claim with sandbox_release_port once its instance exists (Lima
# reports the port from then on) or its spawn fails. Errors if the range is
# exhausted.
sandbox_allocate_port() {
	used_ports="$(sandbox_vm_host_ports)"

	port="$SANDBOX_SSH_PORT_MIN"
	while [ "$port" -le "$SANDBOX_SSH_PORT_MAX" ]; do
		if ! echo "$used_ports" | grep -qx "$port" && sandbox_claim_port "$port"; then
			if sandbox_host_port_free "$port"; then
				echo "$port"
				return 0
			fi
			sandbox_release_port "$port"
		fi
		port=$((port + 1))
	done

	echo "sandbox_allocate_port: no free port in range $SANDBOX_SSH_PORT_MIN-$SANDBOX_SSH_PORT_MAX" >&2
	return 1
}

# sandbox_allocate_ports GUEST_PORTS_CSV [EXTRA_RESERVED_PORTS]
#
# Prints one "guestPort:hostPort" line per guest port. The host port is the
# guest port's own number when free, else the first free one scanning upward
# (to $SANDBOX_FORWARD_PORT_SCAN_MAX). Free means unclaimed by any Lima
# instance or in-flight spawn's port lock (sandbox_claimed_ports), not in
# EXTRA_RESERVED_PORTS, not already handed out by this call, and bindable.
# Errors if a guest port can't be placed.
sandbox_allocate_ports() {
	guest_ports_csv="$1"
	extra_reserved="${2:-}"

	used_ports="$(sandbox_vm_host_ports; sandbox_claimed_ports)"
	[ -n "$extra_reserved" ] && used_ports="$(printf '%s\n%s' "$used_ports" "$extra_reserved")"

	old_ifs="$IFS"
	IFS=','
	set -- $guest_ports_csv
	IFS="$old_ifs"

	for guest_port in "$@"; do
		[ -z "$guest_port" ] && continue

		port="$guest_port"
		host_port=""
		while [ "$port" -le "$SANDBOX_FORWARD_PORT_SCAN_MAX" ]; do
			if ! echo "$used_ports" | grep -qx "$port" && sandbox_host_port_free "$port"; then
				host_port="$port"
				break
			fi
			port=$((port + 1))
		done

		if [ -z "$host_port" ]; then
			echo "sandbox_allocate_ports: no free port at or above $guest_port (scanned up to $SANDBOX_FORWARD_PORT_SCAN_MAX)" >&2
			return 1
		fi

		echo "$guest_port:$host_port"
		used_ports="$(printf '%s\n%s' "$used_ports" "$host_port")"
	done
}

# sandbox_port_forwards_yaml MAPPINGS [TEMPLATE_FRAGMENT]
#
# Prints a top-level `portForwards:` block: one item per sandbox_allocate_ports
# mapping, then TEMPLATE_FRAGMENT (a directory template's port_forwards.yaml,
# typically an `ignore: true` rule for a port its own service listens on)
# verbatim. Both go in one list because YAML can't merge two `portForwards:`
# keys. Prints nothing when both are empty.
sandbox_port_forwards_yaml() {
	mappings="$1"
	template_fragment="${2:-}"

	has_fragment=false
	if [ -n "$template_fragment" ] && [ -s "$template_fragment" ]; then
		has_fragment=true
	fi

	if [ -z "$mappings" ] && ! $has_fragment; then
		return 0
	fi

	echo "portForwards:"

	if [ -n "$mappings" ]; then
		echo "$mappings" | while IFS=':' read -r guest_port host_port; do
			[ -z "$guest_port" ] && continue
			printf -- '- guestPort: %s\n  hostPort: %s\n' "$guest_port" "$host_port"
		done
	fi

	if $has_fragment; then
		cat "$template_fragment"
	fi
}

# sandbox_sed_replacement_escape VALUE
#
# Echoes VALUE with `\`, `&` and `|` backslash-escaped, so it can be used as
# the replacement in a `s|...|...|` sed command and come out literally: `&`
# would otherwise expand to the matched text, `|` would end the command, and
# `\` would start an escape.
sandbox_sed_replacement_escape() {
	printf '%s\n' "$1" | sed -e 's/[\\&|]/\\&/g'
}

# sandbox_render_lima_config TEMPLATE SSH_PORT WORKTREE_PATH [AWS_PROFILE] [DOTFILES_PATH] [REPO_GITDIR] [BASE_TEMPLATE] [PORT_FORWARD_MAPPINGS] [BASE_MOUNTS] [BASE_PORT_FORWARDS] [CREDENTIAL_MOUNTS]
#
# Renders a per-task Lima config to stdout from TEMPLATE:
#
# - The __SANDBOX_*__ path placeholders are substituted, sed-escaped.
#   REPO_GITDIR is the spawning repo's common git directory (sandbox_repo_gitdir),
#   mounted at its own host path because a linked worktree's `.git` file names
#   that absolute path.
# - BASE_TEMPLATE (provision items), BASE_MOUNTS (mount items) and the
#   portForwards block (sandbox_port_forwards_yaml) replace their placeholder
#   lines, so each joins TEMPLATE's existing list rather than adding a second
#   key YAML can't merge. An empty or omitted fragment just deletes the line.
# - Unless CREDENTIAL_MOUNTS is "yes" (spawn's --with-creds), the ~/.config/gh
#   and ~/.aws mounts are dropped: a credential the VM never gets can't be
#   exfiltrated by a prompt injection in the repo.
# - A non-empty AWS_PROFILE is appended as guest env. An empty one is left out,
#   since the AWS CLI would look for a profile literally named "".
sandbox_render_lima_config() {
	template="$1"
	ssh_port="$2"
	worktree_path="$3"
	aws_profile="${4:-}"
	dotfiles_path="${5:-}"
	repo_gitdir="${6:-}"
	base_template="${7:-}"
	port_forward_mappings="${8:-}"
	base_mounts="${9:-}"
	base_port_forwards="${10:-}"
	credential_mounts="${11:-no}"

	port_forwards_file="$(mktemp)"
	sandbox_port_forwards_yaml "$port_forward_mappings" "$base_port_forwards" > "$port_forwards_file"

	sed \
		-e "s|__SANDBOX_SSH_PORT__|$(sandbox_sed_replacement_escape "$ssh_port")|" \
		-e "s|__SANDBOX_WORKTREE_PATH__|$(sandbox_sed_replacement_escape "$worktree_path")|" \
		-e "s|__SANDBOX_DOTFILES_PATH__|$(sandbox_sed_replacement_escape "$dotfiles_path")|" \
		-e "s|__SANDBOX_REPO_GITDIR__|$(sandbox_sed_replacement_escape "$repo_gitdir")|" \
		"$template" | {
			if [ -n "$base_template" ]; then
				sed -e "/^__SANDBOX_BASE_PROVISION__\$/r $base_template" -e "/^__SANDBOX_BASE_PROVISION__\$/d"
			else
				sed -e "/^__SANDBOX_BASE_PROVISION__\$/d"
			fi
		} | {
			if [ -n "$base_mounts" ]; then
				sed -e "/^__SANDBOX_BASE_MOUNTS__\$/r $base_mounts" -e "/^__SANDBOX_BASE_MOUNTS__\$/d"
			else
				sed -e "/^__SANDBOX_BASE_MOUNTS__\$/d"
			fi
		} | {
			if [ -s "$port_forwards_file" ]; then
				sed -e "/^__SANDBOX_PORT_FORWARDS__\$/r $port_forwards_file" -e "/^__SANDBOX_PORT_FORWARDS__\$/d"
			else
				sed -e "/^__SANDBOX_PORT_FORWARDS__\$/d"
			fi
		} | {
			if [ "$credential_mounts" != yes ]; then
				# Drops the whole list item: the `- location:` line and
				# every indented line under it.
				awk '
					skipping && /^  / { next }
					{ skipping = 0 }
					$0 == "- location: \"~/.config/gh\"" { skipping = 1; next }
					$0 == "- location: \"~/.aws\"" { skipping = 1; next }
					{ print }
				'
			else
				cat
			fi
		}

	rm -f "$port_forwards_file"

	if [ -n "$aws_profile" ]; then
		printf 'env:\n  AWS_PROFILE: "%s"\n' "$aws_profile"
	fi
}

# sandbox_repo_gitdir REPO_ROOT
#
# Echoes the repo's common git directory as an absolute path. Not
# REPO_ROOT/.git: REPO_ROOT may itself be a linked worktree, whose `.git` is a
# file.
sandbox_repo_gitdir() {
	(cd "$1" && cd "$(git rev-parse --git-common-dir)" && pwd)
}

# sandbox_repo_name REPO_GITDIR
#
# Echoes the origin repo's directory name. Taken from the git directory rather
# than --show-toplevel so it is "fire", not "fire-worktree-x", when run from
# inside a spawned worktree.
sandbox_repo_name() {
	basename "$(dirname "$1")"
}

# sandbox_root_for REPO_NAME
#
# Echoes the per-repo directory holding a repo's rendered Lima configs,
# worktree records and integrity manifests.
sandbox_root_for() {
	echo "${SANDBOX_WORKTREE_ROOT:-$HOME/.sandbox-worktrees}/$1"
}

# sandbox_root_claim SANDBOX_ROOT REPO_GITDIR [--create]
#
# Checks that SANDBOX_ROOT belongs to the repo whose common git directory is
# REPO_GITDIR. The root is keyed by the repo's directory name alone, so
# ~/src/a/fire and ~/work/fire map to the same one; its `.origin` file records
# the physical path of the gitdir that owns it, and any other repo is refused
# (message on stderr, return 1) before it can read the owner's manifests or
# stop/delete the owner's VMs.
#
# A root with no `.origin` (made before owners were recorded) is adopted by
# the first repo that uses it, with a note on stdout. A root that doesn't exist
# is left alone, unless --create (spawn) makes it and records the owner.
sandbox_root_claim() {
	claim_root="$1"
	claim_gitdir="$(cd "$2" && pwd -P)"
	owner_file="$claim_root/.origin"

	if [ -f "$owner_file" ]; then
		recorded_owner="$(cat "$owner_file")"
		[ "$recorded_owner" = "$claim_gitdir" ] && return 0
		{
			printf "%s: sandbox root '%s' belongs to the repo at '%s', not this one ('%s').\n" \
				"${0##*/}" "$claim_root" "$recorded_owner" "$claim_gitdir"
			printf 'Two repos with the same directory name share that root, so this one\n'
			printf "can't use or tear down its sandboxes. Run the command from that repo,\n"
			printf 'or set SANDBOX_WORKTREE_ROOT to give this repo a root of its own. If\n'
			printf "the repo was moved, update the path in '%s'.\n" "$owner_file"
		} >&2
		return 1
	fi

	if [ -d "$claim_root" ]; then
		printf '%s\n' "$claim_gitdir" > "$owner_file"
		echo "${0##*/}: note: sandbox root '$claim_root' had no recorded owner -- recorded this repo ('$claim_gitdir') as its owner"
	elif [ "${3:-}" = --create ]; then
		mkdir -p "$claim_root"
		printf '%s\n' "$claim_gitdir" > "$owner_file"
	fi
}

# sandbox_worktree_path REPO_GITDIR INSTANCE_NAME
#
# Echoes where spawn puts a task's worktree: beside the origin repo, as
# "<repo>-worktree-<instance>". Not under sandbox_root_for, because endpoint
# security software only lets executables run under certain roots.
sandbox_worktree_path() {
	origin_root="$(dirname "$1")"
	echo "$(dirname "$origin_root")/$(basename "$origin_root")-worktree-$2"
}

# sandbox_task_worktree SANDBOX_ROOT REPO_GITDIR INSTANCE_NAME
#
# Echoes the worktree path spawn recorded for INSTANCE_NAME, or
# sandbox_worktree_path's if there's no record.
sandbox_task_worktree() {
	if [ -f "$1/lima-configs/$3.worktree" ]; then
		cat "$1/lima-configs/$3.worktree"
	else
		sandbox_worktree_path "$2" "$3"
	fi
}

# sandbox_shell_quote VALUE
#
# Echoes VALUE as one single-quoted shell word, including when it's empty.
sandbox_shell_quote() {
	printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

# sandbox_guest_auth_preamble GH_TOKEN CLAUDE_TOKEN
#
# Echoes two shell assignments carrying the forwarded tokens, to prepend to the
# guest bootstrap script on stdin. Not ssh arguments: ssh joins its argv into
# one string for the remote shell to re-split, so an empty gh token would
# vanish and the Claude token would land in its slot (and be sent to GitHub).
# Stdin also keeps both off either machine's `ps`.
sandbox_guest_auth_preamble() {
	printf 'gh_token_in=%s\n' "$(sandbox_shell_quote "${1:-}")"
	printf 'claude_token_in=%s\n' "$(sandbox_shell_quote "${2:-}")"
}
