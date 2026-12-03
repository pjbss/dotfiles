# ssh_config.sh
#
# The `ssh <task-name>` entries (also what VS Code Remote-SSH uses), kept in a
# dotfiles-managed include file so ~/.ssh/config itself is only ever given one
# Include line. Meant to be sourced, not executed directly.

# sandbox_ssh_render_host_block INSTANCE LIMA_SSH_CONFIG_FILE
#
# Prints a `Host INSTANCE` block reusing every option line under the single
# `Host` line of Lima's own per-instance ssh.config, so Lima's SSH settings are
# copied rather than reimplemented.
sandbox_ssh_render_host_block() {
	instance="$1"
	lima_ssh_config="$2"

	{
		printf 'Host %s\n' "$instance"
		sed -n '/^Host /,$p' "$lima_ssh_config" | tail -n +2
	}
}

# _sandbox_ssh_without_host_block FILE INSTANCE
#
# Prints FILE without the "Host INSTANCE" stanza (up to the next blank line),
# or nothing if FILE doesn't exist.
_sandbox_ssh_without_host_block() {
	file="$1"
	instance="$2"

	[ -f "$file" ] || return 0

	awk -v host="Host $instance" '
		BEGIN { skip = 0 }
		$0 == host { skip = 1; next }
		skip && NF == 0 { skip = 0; next }
		skip { next }
		{ print }
	' "$file"
}

# sandbox_ssh_write_entry INCLUDE_FILE INSTANCE BLOCK
#
# Writes BLOCK into INCLUDE_FILE, replacing any existing stanza for INSTANCE and
# leaving the others alone. Creates the file and its directory if needed.
sandbox_ssh_write_entry() {
	include_file="$1"
	instance="$2"
	new_block="$3"

	existing="$(_sandbox_ssh_without_host_block "$include_file" "$instance")"

	mkdir -p "$(dirname "$include_file")"

	tmp="$(mktemp)"
	if [ -n "$existing" ]; then
		printf '%s\n\n' "$existing" > "$tmp"
	fi
	printf '%s\n' "$new_block" >> "$tmp"
	mv "$tmp" "$include_file"
	chmod 600 "$include_file"
}

# sandbox_ssh_remove_entry INCLUDE_FILE INSTANCE
#
# Removes INSTANCE's stanza from INCLUDE_FILE, leaving the others alone. A
# no-op if the file or stanza is already gone.
sandbox_ssh_remove_entry() {
	include_file="$1"
	instance="$2"

	[ -f "$include_file" ] || return 0

	remaining="$(_sandbox_ssh_without_host_block "$include_file" "$instance")"

	tmp="$(mktemp)"
	if [ -n "$remaining" ]; then
		printf '%s\n' "$remaining" > "$tmp"
	fi
	mv "$tmp" "$include_file"
	chmod 600 "$include_file"
}

# sandbox_ssh_ensure_include INCLUDE_FILE SSH_CONFIG_FILE
#
# Prepends "Include INCLUDE_FILE" to SSH_CONFIG_FILE unless that line is already
# there. First, because an Include only applies to Host blocks after it. The
# rest of the file is kept; the file (and ~/.ssh, mode 700) is created if
# needed.
sandbox_ssh_ensure_include() {
	include_file="$1"
	ssh_config_file="$2"

	include_line="Include $include_file"

	if [ -f "$ssh_config_file" ] && grep -qxF "$include_line" "$ssh_config_file"; then
		return 0
	fi

	mkdir -p -m 700 "$(dirname "$ssh_config_file")"

	tmp="$(mktemp)"
	printf '%s\n\n' "$include_line" > "$tmp"
	[ -f "$ssh_config_file" ] && cat "$ssh_config_file" >> "$tmp"
	mv "$tmp" "$ssh_config_file"
	chmod 600 "$ssh_config_file"
}
