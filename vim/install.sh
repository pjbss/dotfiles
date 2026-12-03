#!/bin/sh
# Sourced by the root install.sh, so it returns rather than exits.
install_link "$DOTFILES_HOME/vim" ~/.vim &&
	install_link ~/.vim/vimrc ~/.vimrc &&
	mkdir -p ~/tmp/vim/backup ~/tmp/vim/swap || return 1

# Skipped inside a sandbox VM: this repo is mounted read-only there, and
# submodule init needs to write into .git/modules -- see
# DOTFILES_SANDBOX_GUEST in the root install.sh for the full rationale.
#
# sync first: an existing clone's .git/config keeps each submodule's old url
# until synced, so a plugin re-pointed upstream in .gitmodules would otherwise
# still be fetched from where it used to live.
if [ -z "${DOTFILES_SANDBOX_GUEST:-}" ]; then
	git -C "$DOTFILES_HOME" submodule sync --recursive &&
		git -C "$DOTFILES_HOME" submodule update --init --recursive || return 1
fi

# The plugins moved from pack/plugins/start/ to opt/ (see vimrc). Pulling that
# move leaves the old, populated submodule checkouts behind, and vim would
# still load them -- twice, and even when it skips the vimrc. Warn rather than
# delete: they're untracked now, but deleting directories is the user's call.
if [ -d "$DOTFILES_HOME/vim/pack/plugins/start" ]; then
	echo "vim/install.sh: warning: $DOTFILES_HOME/vim/pack/plugins/start is left over from an older checkout (plugins now live in pack/plugins/opt); delete it" >&2
fi
