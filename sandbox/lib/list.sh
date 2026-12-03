# list.sh
#
# Sandbox discovery for `pj-sbx-list`: the per-task Lima configs pj-sbx-spawn
# writes, correlated with Lima's live status. Needs vm.sh. Meant to be sourced,
# not executed directly.

# sandbox_port_mapping CONFIG_FILE
#
# Prints a rendered Lima config's `--ports` mapping as "hostPort:guestPort,..."
# in `portForwards:` order, or nothing if it has none. Read from the config
# rather than from Lima so it works the same whether the VM is running or not.
sandbox_port_mapping() {
	config_file="$1"

	awk '
		/guestPort:/ { gsub(/[^0-9]/, "", $0); g = $0 }
		/hostPort:/ { gsub(/[^0-9]/, "", $0); h = $0; printf "%s%s:%s", (n++ ? "," : ""), h, g }
	' "$config_file"
}

# sandbox_list_entries ROOT
#
# For every "<root>/<repo>/lima-configs/<instance>.yaml", prints
# "<instance>\t<worktree-path>\t<status>\t<port-mapping>". The worktree path is
# the "<instance>.worktree" record spawn writes beside the config; status is
# Lima's, or "stopped" when Lima has no such instance.
sandbox_list_entries() {
	root="$1"

	live_status="$(sandbox_vm_instances)"

	for config in "$root"/*/lima-configs/*.yaml; do
		[ -e "$config" ] || continue

		instance="$(basename "$config" .yaml)"
		worktree_path="$(cat "${config%.yaml}.worktree" 2>/dev/null || true)"

		status="$(echo "$live_status" | awk -v n="$instance" '$1 == n { print $2 }')"
		status="${status:-stopped}"

		port_mapping="$(sandbox_port_mapping "$config")"

		printf '%s\t%s\t%s\t%s\n' "$instance" "$worktree_path" "$status" "$port_mapping"
	done
}
