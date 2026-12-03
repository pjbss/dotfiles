# vm.sh
#
# Lima VM lifecycle helpers shared by the host-side commands that have to stop
# a sandbox before acting on what it wrote. Meant to be sourced, not executed
# directly.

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
