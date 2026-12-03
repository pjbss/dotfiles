#!/bin/sh
# sandbox.zsh
#
# `pj-sbx-ssh`, the one sandbox command that isn't a bin/ script.

# pj-sbx-ssh <task-name>
#
# Connects into a running sandbox from a terminal, landing in /workspace.
# Uses the ssh Host entry spawn wrote, named by the task's slug.
pj-sbx-ssh() {
	# A subshell, so task.sh's functions and globals stay out of the
	# interactive shell.
	(
		. "$DOTFILES_HOME/sandbox/lib/task.sh"
		ssh -t "$(sandbox_instance_name "$1")" 'cd /workspace && exec "$SHELL" -l'
	)
}
