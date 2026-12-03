#!/bin/sh
# for all directories run their install.sh
SOURCE="$0"
while [ -h "$SOURCE" ] ; do SOURCE="$(readlink "$SOURCE")"; done
DOTFILES_HOME="$( cd -P "$( dirname "$SOURCE" )" && pwd )"

# dotfiles_backup_path, shared with bin/dotfiles-sync-agents and used by the
# module installers sourced below.
. "$DOTFILES_HOME/lib/backup.sh"

# install_link src dst
#
# Safely and idempotently symlinks dst -> src:
# - no-ops if dst is already a symlink pointing at src
# - if dst exists as a real file/dir (or a symlink pointing elsewhere), it is
#   backed up with a timestamped suffix (dotfiles_backup_path) before the
#   symlink is created
install_link() {
	src="$1"
	dst="$2"

	if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
		return 0
	fi

	if [ -e "$dst" ] || [ -L "$dst" ]; then
		backup="$(dotfiles_backup_path "$dst")"
		mv "$dst" "$backup" || return 1
		echo "install_link: backed up $dst -> $backup"
	fi

	ln -s "$src" "$dst" || return 1
	echo "install_link: linked $dst -> $src"
}

# detect_package_manager
#
# Echoes the first available package manager, checked in priority order
# (Homebrew, then apt, then dnf). Echoes nothing if none are found.
detect_package_manager() {
	if command -v brew >/dev/null 2>&1; then
		echo brew
	elif command -v apt-get >/dev/null 2>&1; then
		echo apt
	elif command -v dnf >/dev/null 2>&1; then
		echo dnf
	fi
}

# ensure_installed cmd pkg
#
# No-ops if `cmd` is already on PATH. Otherwise installs `pkg` using the
# package manager detect_package_manager finds, or fails with a clear
# message (rather than an obscure error or a silent skip) if none is
# available.
ensure_installed() {
	cmd="$1"
	pkg="$2"

	if command -v "$cmd" >/dev/null 2>&1; then
		return 0
	fi

	pm="$(detect_package_manager)"
	case "$pm" in
		brew)
			echo "ensure_installed: installing $pkg via Homebrew"
			brew install "$pkg"
			;;
		apt)
			echo "ensure_installed: installing $pkg via apt"
			sudo apt-get update && sudo apt-get install -y "$pkg"
			;;
		dnf)
			echo "ensure_installed: installing $pkg via dnf"
			sudo dnf install -y "$pkg"
			;;
		*)
			echo "ensure_installed: no supported package manager found (checked: brew, apt, dnf) -- please install '$pkg' manually" >&2
			return 1
			;;
	esac
}

# Steps that fail are recorded here and reported at the end, so one broken
# step doesn't stop the others. (No `set -e`: the module installers are
# sourced, and a failure inside one would abort this whole script.)
install_failures=""

# external tools required by dotfiles modules
ensure_installed fzf fzf || install_failures="$install_failures fzf"
# bin/dotfiles-sync-agents merges ~/.claude/settings.json with python3.
ensure_installed python3 python3 || install_failures="$install_failures python3"

for sub_dir in "$DOTFILES_HOME"/*/; do
	module_name="$(basename "$sub_dir")"

	# pj-sbx-spawn runs this same install.sh inside a spawned sandbox VM
	# (with DOTFILES_SANDBOX_GUEST=1) to give the guest the same aliases as
	# the host. Skip the sandbox module itself in that case -- there's no
	# sense installing Lima inside a Lima VM.
	if [ "$module_name" = "sandbox" ] && [ -n "${DOTFILES_SANDBOX_GUEST:-}" ]; then
		continue
	fi

	# A module installer reports failure through its return status (it is
	# sourced, so it returns rather than exits).
	if [ -f "$sub_dir/install.sh" ]; then
		. "$sub_dir/install.sh" || install_failures="$install_failures $module_name"
	fi
done

# Runs in a sandbox VM guest too (DOTFILES_SANDBOX_GUEST=1): ~/.claude and
# ~/.copilot are ordinary writable directories there, not mounts, so this
# renders the guest's own copy of skills/subagents straight from this repo
# (mounted read-only at ~/dotfiles by pj-sbx-spawn), same as on the host.
"$DOTFILES_HOME/bin/dotfiles-sync-agents" || install_failures="$install_failures dotfiles-sync-agents"

if [ -n "$install_failures" ]; then
	echo "install.sh: failed:$install_failures" >&2
	exit 1
fi
