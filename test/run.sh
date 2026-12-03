#!/bin/sh
# run.sh
#
# Runs every `*_test.sh` in this repo and reports one summary. Until now there
# was no entrypoint at all -- 14 test files with no runner, no Makefile, no CI,
# so "run the tests" meant knowing the list by heart. Automated gates (the
# Claude Code Stop hook, the autonomous issue loop) need exactly one command to
# call, which is what `make test` wraps.
#
# Test files are discovered, never enumerated, so a new one is picked up by
# dropping it in any of the test directories -- the same drop-in
# convention as zsh/modules/ and sandbox/templates/. The `|| true` on the find
# matters: not every one of those directories exists in every checkout, and a
# find over a missing directory exits non-zero, which under `set -e` would
# silently truncate the discovery mid-list rather than fail loudly.
#
# Every file is run even after one fails, so a single invocation reports the
# whole picture rather than stopping at the first red file. Each is run as a
# subprocess (not sourced), so one test's fixtures, shadowed `limactl`/`ssh`
# functions, and `set -e` can't leak into the next.
#
# Files run in parallel, TEST_JOBS at a time (default: one per CPU), because
# this suite is the gate every unattended stop and every loop iteration waits
# on, and one file after another it took minutes. Each file's output is
# captured and printed whole, in path order, once all of them have finished:
# the same report a serial run gives, never interleaved. TEST_JOBS=1 runs one
# at a time. A test file therefore keeps its fixtures to itself -- a mktemp
# directory, never a fixed path, a fixed port, or a write into the repo.
#
# Usage: test/run.sh [--help|-h] [PATTERN]
#
# PATTERN, if given, is a literal substring filter on the test file path, for
# iterating on one area without running everything (e.g. `test/run.sh ssh`).

set -eu

SOURCE="$0"
while [ -h "$SOURCE" ]; do SOURCE="$(readlink "$SOURCE")"; done
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
DOTFILES_HOME="$(cd -P "$TEST_DIR/.." && pwd)"

pattern=""
for arg in "$@"; do
	case "$arg" in
		--help | -h)
			sed -n '2,/^$/p' "$SOURCE" | sed 's/^# \{0,1\}//'
			exit 0
			;;
		*)
			pattern="$arg"
			;;
	esac
done

jobs="${TEST_JOBS:-$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 1)}"
case "$jobs" in
	'' | *[!0-9]* | 0)
		echo "test/run.sh: TEST_JOBS must be a positive whole number, got '$jobs'" >&2
		exit 1
		;;
esac

cd "$DOTFILES_HOME"

test_files="$(find test sandbox/test zsh/modules/test agents/test -type f -name '*_test.sh' 2>/dev/null || true)"
test_files="$(printf '%s\n' "$test_files" | sed 's|^\./||' | sort)"

if [ -n "$pattern" ]; then
	test_files="$(printf '%s\n' "$test_files" | grep -F "$pattern" || true)"
fi

if [ -z "$test_files" ]; then
	echo "test/run.sh: no test files found${pattern:+ matching '$pattern'}" >&2
	exit 1
fi

results="$(mktemp -d)"
trap 'rm -rf "$results"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# One `sh -c` per file, TEST_JOBS at a time. Each writes the file's output to
# RESULTS/NAME.out and its exit status to RESULTS/NAME.rc, NAME being the path
# with its slashes flattened, and always exits 0 itself, so xargs carries on
# whatever an earlier file did. stdin is /dev/null, so no test can sit waiting
# on a terminal nobody is watching.
printf '%s\n' "$test_files" | xargs -I {} -P "$jobs" sh -c '
	name="$(printf "%s" "$1" | tr / _)"
	if bash "$1" >"$2/$name.out" 2>&1 </dev/null; then
		echo 0 >"$2/$name.rc"
	else
		echo "$?" >"$2/$name.rc"
	fi
' _ {} "$results"

total=0
failed=0
failed_files=""

for test_file in $test_files; do
	total=$((total + 1))
	printf '\n=== %s ===\n' "$test_file"

	name="$(printf '%s' "$test_file" | tr / _)"
	cat "$results/$name.out" 2>/dev/null || true

	# A missing .rc -- the file never ran to the end -- counts as a failure.
	if [ "$(cat "$results/$name.rc" 2>/dev/null || true)" != 0 ]; then
		failed=$((failed + 1))
		failed_files="$failed_files $test_file"
	fi
done

printf '\n=== summary ===\n'
echo "$total test file(s), $failed failed"

if [ "$failed" -ne 0 ]; then
	for test_file in $failed_files; do
		echo "  FAILED: $test_file"
	done
	exit 1
fi
