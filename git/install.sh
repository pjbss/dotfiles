#!/bin/sh
# Points ~/.gitconfig at this repo's git config through [include] entries
# rather than copying it in, so edits to git/gitconfig.partial take effect
# without a reinstall. local/gitconfig.local is included after the partial so
# it can override it; git ignores an include whose file doesn't exist.
#
# Sourced by the root install.sh, so it returns rather than exits.

if ! command -v git >/dev/null 2>&1; then
	echo "git/install.sh: git not found on PATH" >&2
	return 1
fi

gitcfg_partial="$DOTFILES_HOME/git/gitconfig.partial"
gitcfg_local="$DOTFILES_HOME/local/gitconfig.local"
gitcfg_marker="# dotfiles: managed block from "

# Earlier installs appended a copy of the partial to ~/.gitconfig, starting at
# a marker comment and ending with the include of local/gitconfig.local.
# Replace that block with the includes below.
if [ -f ~/.gitconfig ] && grep -qF "$gitcfg_marker" ~/.gitconfig; then
	gitcfg_tmp="$(mktemp "${TMPDIR:-/tmp}/gitconfig.XXXXXX")" || return 1
	awk -v marker="$gitcfg_marker" '
		in_block {
			block = block $0 "\n"
			if ($0 ~ /^[ \t]*path[ \t]*=.*\/local\/gitconfig\.local[ \t]*$/) {
				in_block = 0
				block = ""
			}
			next
		}
		index($0, marker) == 1 { in_block = 1; block = $0 "\n"; next }
		{ print }
		END { if (in_block) printf "%s", block }
	' ~/.gitconfig > "$gitcfg_tmp" || { rm -f "$gitcfg_tmp"; return 1; }

	if grep -qF "$gitcfg_marker" "$gitcfg_tmp"; then
		rm -f "$gitcfg_tmp"
		echo "git/install.sh: found '$gitcfg_marker' in ~/.gitconfig but not the local/gitconfig.local include that ends that block; remove it by hand" >&2
		return 1
	fi

	gitcfg_backup=~/.gitconfig.dotfiles-backup.$(date +%Y%m%d%H%M%S)
	cp ~/.gitconfig "$gitcfg_backup" || { rm -f "$gitcfg_tmp"; return 1; }
	echo "git/install.sh: backed up ~/.gitconfig -> $gitcfg_backup"
	cat "$gitcfg_tmp" > ~/.gitconfig || { rm -f "$gitcfg_tmp"; return 1; }
	rm -f "$gitcfg_tmp"
	echo "git/install.sh: removed the copied dotfiles block from ~/.gitconfig"
fi

# gitcfg_has_include PATH
#
# Succeeds if ~/.gitconfig already has include.path = PATH.
gitcfg_has_include() {
	git config --global --get-all include.path 2>/dev/null | grep -qxF "$1"
}

if ! gitcfg_has_include "$gitcfg_partial"; then
	# The local include must come after the partial, so drop it before
	# adding the partial and let the step below re-add it.
	if gitcfg_has_include "$gitcfg_local"; then
		git config --global --fixed-value --unset-all include.path "$gitcfg_local" || return 1
	fi
	git config --global --add include.path "$gitcfg_partial" || return 1
	echo "git/install.sh: included $gitcfg_partial in ~/.gitconfig"
fi

if ! gitcfg_has_include "$gitcfg_local"; then
	git config --global --add include.path "$gitcfg_local" || return 1
	echo "git/install.sh: included $gitcfg_local in ~/.gitconfig"
fi
