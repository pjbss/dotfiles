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
		git -C "$DOTFILES_HOME" submodule update --init --recursive
fi
