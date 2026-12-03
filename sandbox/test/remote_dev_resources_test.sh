#!/bin/bash
# remote_dev_resources_test.sh
#
# Tests that every rendered sandbox config meets JetBrains' requirements for
# a remote-development host (PyCharm via Gateway over SSH): 4 cores, 8 GB of
# RAM, and swap, which JetBrains recommends and Ubuntu's cloud image lacks.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
SANDBOX_DIR="$(cd -P "$TEST_DIR/.." && pwd)"
DOTFILES_HOME="$(cd -P "$SANDBOX_DIR/.." && pwd)"

. "$DOTFILES_HOME/test/assert.sh"
. "$SANDBOX_DIR/lib/task.sh"

template="$SANDBOX_DIR/lima-template.yaml"

for creds in yes no; do
	rendered="$(sandbox_render_lima_config "$template" 60022 /wt "" /df /gd "" "" "" "" "$creds")"
	assert_eq "1" "$(printf '%s\n' "$rendered" | grep -c '^cpus: 4$' || true)" \
		"the rendered config (creds=$creds) pins exactly one 'cpus: 4'"
	assert_eq "1" "$(printf '%s\n' "$rendered" | grep -c '^memory: "8GiB"$' || true)" \
		"the rendered config (creds=$creds) sets exactly one 'memory: \"8GiB\"'"
	assert_contains "$rendered" "mkswap /swapfile" \
		"the rendered config (creds=$creds) provisions a swapfile"
	assert_contains "$rendered" "/swapfile none swap sw 0 0" \
		"the rendered config (creds=$creds) keeps the swapfile across reboots"
done

assert_report
