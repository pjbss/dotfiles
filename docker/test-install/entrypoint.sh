#!/bin/sh
# Copies the read-only bind-mounted repo into the sandbox user's own $HOME,
# then either:
#   (no argument) runs install.sh twice (to exercise idempotency) and drops
#                 into an interactive shell so the result can be inspected by
#                 hand, or
#   --check       runs check.sh, which runs install.sh twice and asserts on
#                 the result, and exits with its status -- no terminal needed.
# All inside a throwaway container, never touching the real machine's home
# directory.
#
# The copy is what makes the repo writable: vim/install.sh runs `git
# submodule update`, which writes into .git/modules and the submodule working
# trees. That needs the network (it clones from the URLs in .gitmodules), and
# the container has it, so DOTFILES_SANDBOX_GUEST is deliberately *not* set:
# the point is to run the install exactly as a fresh workstation would.
set -e

mode="${1:-}"
case "$mode" in
	"" | --check) ;;
	*)
		echo "dotfiles-test-entrypoint: unknown argument '$mode' (expected nothing or --check)" >&2
		exit 2
		;;
esac

if [ ! -d /dotfiles-src ]; then
	echo "dotfiles-test-entrypoint: expected the repo bind-mounted read-only at /dotfiles-src" >&2
	exit 1
fi

cp -R /dotfiles-src /home/tester/dotfiles

# A git worktree's .git is a file pointing at a gitdir inside the main
# checkout's .git, which dotfiles-test-install mounts read-only at its host
# path. Give the copy a real repository of its own instead -- cloned from the
# source, reset to its HEAD, keeping the copied working tree (uncommitted
# changes included) -- so the submodule update has somewhere writable to go.
if [ -f /home/tester/dotfiles/.git ]; then
	head_sha="$(git -c safe.directory='*' -C /dotfiles-src rev-parse HEAD)"
	# Cloned from the common dir, not the worktree: a local clone copies
	# objects straight out of the source's gitdir, and a worktree's own
	# gitdir has none.
	common_dir="$(git -c safe.directory='*' -C /dotfiles-src rev-parse --path-format=absolute --git-common-dir)"
	rm /home/tester/dotfiles/.git
	git -c safe.directory='*' clone -q --no-checkout "$common_dir" /tmp/dotfiles-clone
	mv /tmp/dotfiles-clone/.git /home/tester/dotfiles/.git
	rm -rf /tmp/dotfiles-clone
	git -C /home/tester/dotfiles reset -q "$head_sha"

	# Submodules populated in the worktree came along in the copy, but their
	# .git files point (by relative path) at the worktree's own gitdir, under
	# the main checkout's .git/worktrees/, which doesn't resolve here, so
	# `git submodule update` fails on them. Empty those paths, as in a fresh
	# clone, so install.sh's submodule update clones them anew.
	git -C /home/tester/dotfiles config -f .gitmodules --get-regexp '^submodule\..*\.path$' |
		while read -r _key submodule_path; do
			rm -rf "/home/tester/dotfiles/$submodule_path"
			mkdir -p "/home/tester/dotfiles/$submodule_path"
		done
fi

chown -R tester:tester /home/tester/dotfiles

if [ "$mode" = "--check" ]; then
	exec su - tester -c '/usr/local/bin/dotfiles-test-check ~/dotfiles'
fi

exec su - tester -c '
	set -e
	cd ~/dotfiles

	echo "=== install.sh (1st run) ==="
	./install.sh
	echo

	echo "=== install.sh (2nd run, confirming idempotency) ==="
	./install.sh
	echo

	echo "Sandbox \$HOME is $HOME -- this is NOT your real home directory."
	echo "Inspect ~/.zshrc, ~/.gitconfig, ~/.vimrc, prompt segments, etc, then exit when done."
	exec zsh
'
