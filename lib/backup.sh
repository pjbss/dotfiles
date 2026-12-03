# lib/backup.sh
#
# The one naming rule for every backup this repo makes before it replaces a
# user's file or directory. Sourced by install.sh (and so by the module
# installers it sources) and by bin/dotfiles-sync-agents. POSIX sh, and valid
# zsh too.

# dotfiles_backup_path PATH
#
# Echoes a backup name for PATH that nothing occupies yet:
# PATH.dotfiles-backup.<YYYYmmddHHMMSS>, or, if that is taken, the same name
# with .1, .2, ... appended. The timestamp only has second resolution, so two
# backups of one path within a second would otherwise share a name and the
# second would overwrite the first -- losing the very copy the backup exists
# to keep.
dotfiles_backup_path() {
	_dotfiles_backup_base="$1.dotfiles-backup.$(date +%Y%m%d%H%M%S)"
	_dotfiles_backup_candidate="$_dotfiles_backup_base"
	_dotfiles_backup_n=0
	while [ -e "$_dotfiles_backup_candidate" ] || [ -L "$_dotfiles_backup_candidate" ]; do
		_dotfiles_backup_n=$((_dotfiles_backup_n + 1))
		_dotfiles_backup_candidate="$_dotfiles_backup_base.$_dotfiles_backup_n"
	done
	echo "$_dotfiles_backup_candidate"
}
