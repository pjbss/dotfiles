# color.sh
#
# ANSI color variables shared by the `pj-` commands, so they agree on what each
# color means. Meant to be sourced, not executed directly.

# sandbox_color_supported
#
# True when stdout and stderr are both terminals and $NO_COLOR is unset. Both,
# so color can't leak into whichever stream is redirected (the tests capture
# `2>&1`). A function of its own so tests can shadow it.
sandbox_color_supported() {
	[ -z "${NO_COLOR:-}" ] && [ -t 1 ] && [ -t 2 ]
}

# sandbox_color_init
#
# Sets C_BOLD/C_DIM/C_RED/C_GREEN/C_YELLOW/C_BLUE/C_MAGENTA/C_CYAN/C_RESET to
# escape sequences when sandbox_color_supported, else to empty strings, so
# callers can wrap text unconditionally. Runs once on source.
sandbox_color_init() {
	if sandbox_color_supported; then
		C_BOLD="$(printf '\033[1m')"
		C_DIM="$(printf '\033[2m')"
		C_RED="$(printf '\033[31m')"
		C_GREEN="$(printf '\033[32m')"
		C_YELLOW="$(printf '\033[33m')"
		C_BLUE="$(printf '\033[34m')"
		C_MAGENTA="$(printf '\033[35m')"
		C_CYAN="$(printf '\033[36m')"
		C_RESET="$(printf '\033[0m')"
	else
		C_BOLD=""
		C_DIM=""
		C_RED=""
		C_GREEN=""
		C_YELLOW=""
		C_BLUE=""
		C_MAGENTA=""
		C_CYAN=""
		C_RESET=""
	fi
}

sandbox_color_init
