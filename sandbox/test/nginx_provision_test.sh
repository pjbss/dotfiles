#!/bin/bash
# nginx_provision_test.sh
#
# Tests that every sandbox VM gets nginx installed in the unconditional
# system provision step, for project Makefiles (sparkwatch/frontend) that run
# it themselves. The distro package enables and starts a default site on
# port 80 as a side effect; the step stops and disables that service so it
# doesn't squat on the port a project's own nginx wants.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
SANDBOX_DIR="$(cd -P "$TEST_DIR/.." && pwd)"
DOTFILES_HOME="$(cd -P "$SANDBOX_DIR/.." && pwd)"

. "$DOTFILES_HOME/test/assert.sh"
. "$SANDBOX_DIR/lib/task.sh"

template="$SANDBOX_DIR/lima-template.yaml"

# system_steps RENDERED -- the body of every `mode: system` provision item.
system_steps() {
	printf '%s\n' "$1" | awk '
		/^- mode: / { in_sys = ($0 == "- mode: system"); next }
		/^[^ ]/ { in_sys = 0 }
		in_sys { print }
	'
}

for creds in yes no; do
	steps="$(system_steps "$(sandbox_render_lima_config "$template" 60022 /wt "" /df /gd "" "" "" "" "$creds")")"
	assert_contains "$steps" "command -v nginx" \
		"the system step (creds=$creds) guards the nginx install so re-boots are a no-op"
	assert_contains "$steps" 'need="$need nginx"' \
		"the system step (creds=$creds) queues nginx for the batched apt install"
	assert_contains "$steps" "systemctl disable --now nginx" \
		"the system step (creds=$creds) leaves the distro nginx service stopped and disabled"
done

assert_report
