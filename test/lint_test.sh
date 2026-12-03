#!/bin/bash
# lint_test.sh
#
# Tests for test/lint.sh's handling of an optional shellcheck. The case that
# matters is a shellcheck binary that's on PATH but can't execute -- endpoint
# security killing it reads as exit 137 (`Killed: 9`) -- which must be skipped
# like a missing one rather than reported as a lint failure in every file.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
DOTFILES_HOME="$(cd -P "$TEST_DIR/.." && pwd)"

. "$TEST_DIR/assert.sh"

fixture_root="$(mktemp -d)"
trap 'rm -rf "$fixture_root"' EXIT

# --- a shellcheck that's present but killed on launch ---

killed_bin="$fixture_root/killed-bin"
mkdir -p "$killed_bin"
printf '#!/bin/sh\nexit 137\n' > "$killed_bin/shellcheck"
chmod +x "$killed_bin/shellcheck"

if out="$(PATH="$killed_bin:$PATH" "$DOTFILES_HOME/test/lint.sh" 2>&1)"; then rc=0; else rc=$?; fi
assert_exit_code 0 "$rc" "lint passes when shellcheck is present but can't run"
assert_contains "$out" "lint: shellcheck present but not runnable -- syntax check only" "lint says it skipped the unrunnable shellcheck"
assert_not_contains "$out" "SHELLCHECK FAIL" "no file is blamed for the broken shellcheck"

assert_report
