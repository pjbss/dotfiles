#!/bin/bash
# containerd_disabled_test.sh
#
# Tests that every rendered sandbox config turns off Lima's built-in
# containerd/nerdctl. Sandboxes get containers from Docker (installed in the
# system provision step); nothing uses nerdctl. Left at Lima's default
# (rootless containerd for the user), Lima's first-boot
# 40-install-containerd.sh runs `chown -R` over the guest's ~/.config, which
# fails with EROFS on the read-only ~/.config/gh credential mount. Lima then
# reports boot as failed, `limactl start` exits non-zero, and pj-sbx-spawn
# stops before writing the VM's SSH host entry.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
SANDBOX_DIR="$(cd -P "$TEST_DIR/.." && pwd)"
DOTFILES_HOME="$(cd -P "$SANDBOX_DIR/.." && pwd)"

. "$DOTFILES_HOME/test/assert.sh"
. "$SANDBOX_DIR/lib/task.sh"

template="$SANDBOX_DIR/lima-template.yaml"

# containerd_block RENDERED -- the top-level `containerd:` mapping, header
# line included, up to the next top-level key.
containerd_block() {
	printf '%s\n' "$1" | awk '
		/^containerd:/ { inside = 1; print; next }
		inside && /^[^ #]/ { inside = 0 }
		inside { print }
	'
}

for creds in yes no; do
	rendered="$(sandbox_render_lima_config "$template" 60022 /wt "" /df /gd "" "" "" "" "$creds")"
	block="$(containerd_block "$rendered")"
	assert_contains "$block" "containerd:" \
		"the rendered config (creds=$creds) sets containerd explicitly instead of taking Lima's default"
	assert_contains "$block" "  system: false" \
		"the rendered config (creds=$creds) disables Lima's system containerd"
	assert_contains "$block" "  user: false" \
		"the rendered config (creds=$creds) disables Lima's rootless user containerd"
	assert_eq "1" "$(printf '%s\n' "$rendered" | grep -c '^containerd:' || true)" \
		"the rendered config (creds=$creds) has exactly one containerd key"
done

assert_report
