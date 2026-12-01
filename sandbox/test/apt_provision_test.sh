#!/bin/bash
# apt_provision_test.sh
#
# Tests that a sandbox VM's first boot refreshes the apt package lists once,
# not once per package. Each `apt-get update` costs tens of seconds (it
# re-downloads every configured repo's index), and the system step used to
# run one per package plus two inside get.docker.com. Now every third-party
# repo (Docker, GitHub CLI) is added up front, then a single update, then a
# single install of whatever is missing. zsh rides along in that batch so
# pj-sbx-spawn's post-boot bootstrap finds it and skips its own update, and
# tmux rides along too, so pj-sbx-run's loop can outlive a dropped ssh session.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
SANDBOX_DIR="$(cd -P "$TEST_DIR/.." && pwd)"
DOTFILES_HOME="$(cd -P "$SANDBOX_DIR/.." && pwd)"

. "$DOTFILES_HOME/test/assert.sh"
. "$SANDBOX_DIR/lib/task.sh"

template="$SANDBOX_DIR/lima-template.yaml"

# system_steps RENDERED -- the body of every `mode: system` provision item,
# comment lines dropped so prose that mentions a command isn't counted as it.
system_steps() {
	printf '%s\n' "$1" | awk '
		/^- mode: / { in_sys = ($0 == "- mode: system"); next }
		/^[^ ]/ { in_sys = 0 }
		in_sys && !/^[ ]*#/ { print }
	'
}

# queued STEPS -- every package named on a `need="$need ..."` line.
queued() {
	printf '%s\n' "$1" | sed -n 's/.*need="\$need \([^"]*\)".*/\1/p' | tr ' ' '\n'
}

# line_of TEXT PATTERN -- line number of PATTERN's first fixed-string match.
line_of() {
	printf '%s\n' "$1" | grep -nF -m1 -- "$2" | cut -d: -f1
}

for creds in yes no; do
	steps="$(system_steps "$(sandbox_render_lima_config "$template" 60022 /wt "" /df /gd "" "" "" "" "$creds")")"

	assert_eq "1" "$(printf '%s\n' "$steps" | grep -c 'apt-get update' || true)" \
		"the system step (creds=$creds) refreshes the apt lists exactly once"
	assert_not_contains "$steps" "get.docker.com" \
		"the system step (creds=$creds) adds Docker's apt repo itself instead of running get.docker.com, which does its own updates"

	update_line="$(line_of "$steps" "apt-get update")"
	docker_repo_line="$(line_of "$steps" "download.docker.com/linux/ubuntu")"
	gh_repo_line="$(line_of "$steps" "cli.github.com/packages")"
	assert_ok "the system step (creds=$creds) adds the Docker repo before the one update" \
		[ "${docker_repo_line:-999999}" -lt "${update_line:-0}" ]
	assert_ok "the system step (creds=$creds) adds the GitHub CLI repo before the one update" \
		[ "${gh_repo_line:-999999}" -lt "${update_line:-0}" ]

	queue="$(queued "$steps")"
	for pkg in docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin nodejs npm gh git-lfs nginx zsh tmux; do
		assert_eq "$pkg" "$(printf '%s\n' "$queue" | grep -xF -- "$pkg" || true)" \
			"the system step (creds=$creds) queues $pkg for the batched install"
	done
	assert_contains "$steps" 'apt-get install -y $need' \
		"the system step (creds=$creds) installs everything missing in one apt-get install"
	assert_contains "$steps" 'if [ -n "$need" ]; then' \
		"the system step (creds=$creds) skips the update entirely on a re-boot with nothing missing"
done

for base in python3.12 python3.14; do
	body="$(cat "$SANDBOX_DIR/templates/$base")"
	assert_not_contains "$body" "apt-get update" \
		"the $base base template relies on the main step's lists and add-apt-repository's own refresh, with no extra update"
	assert_contains "$body" "add-apt-repository -y ppa:deadsnakes/ppa" \
		"the $base base template still adds the deadsnakes PPA (which refreshes the lists)"
done

assert_report
