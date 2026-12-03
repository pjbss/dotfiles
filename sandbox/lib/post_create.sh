# post_create.sh
#
# Resolves `pj-sbx-spawn --post-create`'s value. Meant to be sourced, not
# executed directly.

# sandbox_post_create_resolve VALUE REPO_ROOT
#
# If VALUE names an existing file -- relative to REPO_ROOT, or absolute so a
# script shared across projects can live outside the repo -- prints its current
# content and returns 0: run it as a script. Otherwise prints VALUE and
# returns 1: run it as a shell command.
sandbox_post_create_resolve() {
	value="$1"
	repo_root="$2"
	case "$value" in
		/*) candidate="$value" ;;
		*) candidate="$repo_root/$value" ;;
	esac

	if [ -f "$candidate" ]; then
		cat "$candidate"
		return 0
	fi

	echo "$value"
	return 1
}
