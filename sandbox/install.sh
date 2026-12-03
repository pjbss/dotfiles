#!/bin/sh
# external tools required by the sandbox module
#
# Lima comes from Homebrew (the pj-sbx-* commands target a macOS host); apt
# and dnf have no `lima` package, so asking them for one fails every install
# on a fresh Linux machine. Without Homebrew, say how to get it and move on
# rather than fail the whole install over an optional module.
if ! command -v limactl >/dev/null 2>&1 && [ "$(detect_package_manager)" != brew ]; then
	echo "sandbox/install.sh: limactl not found and Homebrew isn't available -- skipping; install Lima (https://lima-vm.io) to use the pj-sbx-* commands" >&2
	return 0
fi
ensure_installed limactl lima
