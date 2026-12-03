# vm.sh
#
# Lima VM queries and lifecycle helpers. Meant to be sourced, not executed
# directly.

# sandbox_vm_list_json
#
# `limactl list --json`: one JSON object per instance, one per line, or nothing
# if limactl fails. Callers grep it rather than parse it, picking keys unique
# enough not to collide with the nested config.
sandbox_vm_list_json() {
	limactl list --json 2>/dev/null || true
}

# sandbox_vm_instances
#
# Prints "<name> <status>" for every Lima instance. Takes each line's first
# "name"/"status" match, which is the instance's own top-level field: Lima also
# nests config.user.name (the guest username) on the same line.
sandbox_vm_instances() {
	sandbox_vm_list_json | while IFS= read -r line; do
		name="$(echo "$line" | grep -Eo '"name":"[^"]*"' | head -1 | sed -E 's/.*:"(.*)"/\1/')"
		status="$(echo "$line" | grep -Eo '"status":"[^"]*"' | head -1 | sed -E 's/.*:"(.*)"/\1/')"
		[ -n "$name" ] && printf '%s %s\n' "$name" "$status"
	done
}

# sandbox_vm_host_ports
#
# Prints every host port claimed by a Lima instance, one per line: each
# instance's sshLocalPort and every config.portForwards[].hostPort.
sandbox_vm_host_ports() {
	# `|| true`: no match is not an error, and sh's `set -e` would treat it as one.
	sandbox_vm_list_json | grep -Eo '"(sshLocalPort|hostPort)":[0-9]+' | grep -Eo '[0-9]+$' || true
}

# sandbox_vm_status INSTANCE
#
# Echoes Lima's status for INSTANCE (Running, Stopped, Broken, ...), or
# nothing when Lima has no instance by that name.
sandbox_vm_status() {
	limactl list "$1" >/dev/null 2>&1 || return 0
	limactl list --format '{{.Status}}' "$1" 2>/dev/null || true
}

# sandbox_vm_stop INSTANCE
#
# Makes sure INSTANCE isn't running, and returns 0 once that holds: stopped
# here, already stopped (the usual state after a host reboot), or unknown to
# Lima altogether. `limactl stop` errors on an instance that isn't running, so
# it's only called on one that is; if a plain stop doesn't take, a forced one
# is tried. Returns 1 only when the instance still reports Running after both.
#
# The integrity checks depend on this: verifying while the guest can still
# write leaves it a window to plant something between the check and the
# host-side git command that would run it.
sandbox_vm_stop() {
	[ "$(sandbox_vm_status "$1")" = Running ] || return 0

	limactl stop "$1" || true
	[ "$(sandbox_vm_status "$1")" = Running ] || return 0

	limactl stop --force "$1" || true
	[ "$(sandbox_vm_status "$1")" != Running ]
}
