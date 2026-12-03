#!/bin/sh
# jetbrains profile: nothing to install. Gateway downloads the IDE backend
# into the guest user's home when it first connects, through the proxy and
# this profile's allowlist. Run as root at provision time.
set -eux
