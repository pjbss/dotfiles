# pj-hook-lib.sh
#
# Sourced by the pj-hook-* scripts beside it (synced together into
# ~/.claude/hooks/). Not a hook itself; no settings.json entry points at it.

# pj_hook_project_test_cmd
#
# Prints the project's own test command for the current directory, or nothing
# when it has none: an executable ./.pj/test, else `make test` when the
# Makefile has a `test` target. The same order pj-run-issues resolves its
# gate in, after its --test-cmd (which reaches the hooks as PJ_TEST_CMD).
pj_hook_project_test_cmd() {
	if [ -x .pj/test ]; then
		echo "./.pj/test"
	elif [ -f Makefile ] && grep -q '^test:' Makefile 2>/dev/null; then
		echo "make test"
	fi
}
