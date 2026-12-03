# base_template.sh
#
# `--template <name>` resolution for `pj-sbx-spawn`. Each name is an entry
# under sandbox/templates/ or the gitignored local/sandbox/templates/ (local
# wins on a clash), so adding a template is a one-file change. An entry is a
# flat provisioning file, or a directory that can also carry mounts, port
# forwards and host files. Meant to be sourced, not executed directly.

# sandbox_base_template_name_valid NAME
#
# True (exit 0) if NAME can only ever name an entry directly inside a
# templates directory: not empty, no `/`, and not starting with `.` (which
# rules out `.`, `..` and hidden entries). NAME may come from a cloned repo's
# `.pj/sandbox-template`, and a template can copy host files into the guest
# or mount host paths, so a name like `../../agents` must never resolve.
sandbox_base_template_name_valid() {
	case "$1" in
		'' | .* | */*) return 1 ;;
	esac
	return 0
}

# sandbox_base_template_path CHECKED_IN_DIR LOCAL_DIR NAME
#
# Prints NAME's template path (file or directory), LOCAL_DIR's first, and
# returns 0. Returns 1 if NAME is in neither directory (neither needs to
# exist), which also refuses a comma-separated "a,b": one template per sandbox.
# An invalid NAME returns 1 with the reason on stderr.
sandbox_base_template_path() {
	checked_in_dir="$1"
	local_dir="$2"
	name="$3"

	if ! sandbox_base_template_name_valid "$name"; then
		echo "sandbox_base_template_path: invalid template name '$name' -- a template name can't be empty, contain '/', or start with '.'" >&2
		return 1
	fi

	local_candidate="$local_dir/$name"
	if [ -e "$local_candidate" ]; then
		echo "$local_candidate"
		return 0
	fi

	checked_in_candidate="$checked_in_dir/$name"
	if [ -e "$checked_in_candidate" ]; then
		echo "$checked_in_candidate"
		return 0
	fi

	return 1
}

# sandbox_base_template_provision_path TEMPLATE_PATH
#
# Prints the provisioning fragment for __SANDBOX_BASE_PROVISION__: a flat
# template itself, or a directory's provision.yaml if it has one.
sandbox_base_template_provision_path() {
	template_path="$1"

	if [ -f "$template_path" ]; then
		echo "$template_path"
		return 0
	fi

	if [ -d "$template_path" ]; then
		candidate="$template_path/provision.yaml"
		if [ -f "$candidate" ]; then
			echo "$candidate"
		fi
	fi
}

# sandbox_base_template_mounts_path TEMPLATE_PATH
#
# Prints a directory template's mounts.yaml (a Lima mounts-list fragment for
# __SANDBOX_BASE_MOUNTS__), or nothing.
sandbox_base_template_mounts_path() {
	template_path="$1"

	if [ -d "$template_path" ]; then
		candidate="$template_path/mounts.yaml"
		if [ -f "$candidate" ]; then
			echo "$candidate"
		fi
	fi
}

# sandbox_base_template_port_forwards_path TEMPLATE_PATH
#
# Prints a directory template's port_forwards.yaml (a Lima portForwards-list
# fragment, typically an `ignore: true` rule suppressing Lima's catch-all
# forward for a port the template's service listens on; lima-vm/lima#2901),
# or nothing.
sandbox_base_template_port_forwards_path() {
	template_path="$1"

	if [ -d "$template_path" ]; then
		candidate="$template_path/port_forwards.yaml"
		if [ -f "$candidate" ]; then
			echo "$candidate"
		fi
	fi
}

# sandbox_base_template_files_path TEMPLATE_PATH
#
# Prints a directory template's `files` manifest, or nothing.
sandbox_base_template_files_path() {
	template_path="$1"

	if [ -d "$template_path" ]; then
		candidate="$template_path/files"
		if [ -f "$candidate" ]; then
			echo "$candidate"
		fi
	fi
}

# sandbox_base_template_files_provision_yaml MANIFEST_PATH
#
# MANIFEST_PATH lists `HOST_PATH:GUEST_PATH` pairs, one per line. For each,
# prints a Lima `mode: data` provision item embedding HOST_PATH's current
# content, owned by the guest user, mode 0600. A snapshot taken at spawn, not a
# live view: Lima only mounts directories, so a single file can't be mounted.
# A leading `~/` in HOST_PATH expands against $HOME. Prints nothing for an
# empty or missing MANIFEST_PATH.
sandbox_base_template_files_provision_yaml() {
	manifest_path="$1"

	[ -z "$manifest_path" ] && return 0
	[ -f "$manifest_path" ] || return 0

	while IFS=: read -r host_path guest_path || [ -n "$host_path" ]; do
		[ -z "$host_path" ] && continue

		case "$host_path" in
			"~/"*) expanded_host_path="$HOME/${host_path#\~/}" ;;
			*) expanded_host_path="$host_path" ;;
		esac

		echo "- mode: data"
		echo "  path: \"$guest_path\""
		echo "  owner: \"{{.User}}:{{.User}}\""
		echo "  permissions: \"0600\""
		echo "  content: |"
		sed 's/^/    /' "$expanded_host_path"
	done < "$manifest_path"
}

# sandbox_base_template_list CHECKED_IN_DIR LOCAL_DIR
#
# Prints every valid template name, one per line, sorted, read live from both
# directories. A LOCAL_DIR name is tagged " (local)" (in $C_YELLOW, if set) and
# hides a checked-in one of the same name.
sandbox_base_template_list() {
	checked_in_dir="$1"
	local_dir="$2"

	local_names=""
	if [ -d "$local_dir" ]; then
		local_names="$(ls -1 "$local_dir")"
	fi

	{
		if [ -n "$local_names" ]; then
			printf '%s\n' "$local_names" | sed "s/\$/ ${C_YELLOW:-}(local)${C_RESET:-}/"
		fi

		if [ -d "$checked_in_dir" ]; then
			ls -1 "$checked_in_dir" | while IFS= read -r name; do
				if ! printf '%s\n' "$local_names" | grep -qxF "$name"; then
					echo "$name"
				fi
			done
		fi
	} | sort -k1,1
}

# sandbox_base_template_names_block CHECKED_IN_DIR LOCAL_DIR
#
# Prints an "Available --template names:" header (in $C_CYAN, if set) and the
# indented names: the block spawn's --help and template errors share.
sandbox_base_template_names_block() {
	checked_in_dir="$1"
	local_dir="$2"

	printf '%sAvailable --template names:%s\n' "${C_CYAN:-}" "${C_RESET:-}"
	sandbox_base_template_list "$checked_in_dir" "$local_dir" | sed 's/^/  /'
}

# sandbox_template_name_from_file PATH
#
# Prints the first non-blank line of PATH (a repo's `.pj/sandbox-template`),
# whitespace and any \r trimmed. Returns 1, printing nothing, if PATH is
# missing or blank. The caller validates the name as it would a flag value.
sandbox_template_name_from_file() {
	[ -f "$1" ] || return 1
	template_file_name="$(awk 'NF { sub(/^[ \t]+/, ""); sub(/[ \t\r]+$/, ""); print; exit }' "$1")"
	[ -n "$template_file_name" ] || return 1
	echo "$template_file_name"
}
