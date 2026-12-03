#!/bin/bash
# task_test.sh
#
# Plain-shell unit tests for sandbox/lib/task.sh: task-name slugifying, port
# allocation and Lima config rendering.

set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
TEST_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
SANDBOX_DIR="$(cd -P "$TEST_DIR/.." && pwd)"

. "$SANDBOX_DIR/lib/task.sh"
. "$SANDBOX_DIR/lib/vm.sh"

failures=0

assert_eq() {
	expected="$1"
	actual="$2"
	message="$3"

	if [ "$expected" != "$actual" ]; then
		echo "FAIL: $message (expected '$expected', got '$actual')"
		failures=$((failures + 1))
	else
		echo "PASS: $message"
	fi
}

# Asserts $1 matches the Lima instance-name identifier regex.
assert_lima_valid_name() {
	candidate="$1"
	message="$2"

	if echo "$candidate" | grep -Eq '^[A-Za-z0-9]+([._-][A-Za-z0-9]+)*$'; then
		echo "PASS: $message (got '$candidate')"
	else
		echo "FAIL: $message (got '$candidate')"
		failures=$((failures + 1))
	fi
}

# --- sandbox_instance_name ---

name1="$(sandbox_instance_name 'my task')"
name2="$(sandbox_instance_name 'my task')"
assert_eq "$name1" "$name2" "sandbox_instance_name is deterministic for the same task name"

slugified="$(sandbox_instance_name 'My Task!! Foo_Bar  #42')"
assert_lima_valid_name "$slugified" "sandbox_instance_name produces a Lima-valid name for spaces/uppercase/special chars"

degenerate="$(sandbox_instance_name '!!!')"
assert_lima_valid_name "$degenerate" "sandbox_instance_name produces a Lima-valid name even when the task name is all special characters"

# --- sandbox_allocate_port ---

# Port claims go to a throwaway directory, never under $HOME.
port_lock_dir="$(mktemp -d)"
trap 'rm -rf "$port_lock_dir"' EXIT
export SANDBOX_PORT_LOCK_DIR="$port_lock_dir"

# reset_port_locks -- forget every claim, as if no spawn were in flight.
reset_port_locks() {
	rm -rf "${port_lock_dir:?}"/*
}

# Stub `limactl` and the bind probe as shell functions: functions are looked up
# before PATH, so this shadows the real binary for any code in this process
# that just calls `limactl ...` (which is exactly what sandbox_allocate_port
# does), and every port binds unless a test says otherwise.
limactl() {
	echo ""
}
sandbox_host_port_free() {
	return 0
}

no_sandboxes_port="$(sandbox_allocate_port)"
if [ "$no_sandboxes_port" -ge "$SANDBOX_SSH_PORT_MIN" ] && [ "$no_sandboxes_port" -le "$SANDBOX_SSH_PORT_MAX" ]; then
	echo "PASS: sandbox_allocate_port allocates a port from the defined range when no sandboxes are running (got $no_sandboxes_port)"
else
	echo "FAIL: sandbox_allocate_port allocates a port from the defined range when no sandboxes are running (got $no_sandboxes_port)"
	failures=$((failures + 1))
fi
assert_eq "$$" "$(cat "$port_lock_dir/$no_sandboxes_port.lock/pid" 2>/dev/null)" \
	"sandbox_allocate_port locks the port it hands out, under the caller's pid"

# Two spawns picking before either's instance exists: Lima reports nothing for
# either, so only the lock keeps them apart.
reset_port_locks
first_pick="$(sandbox_allocate_port)"
second_pick="$(sandbox_allocate_port)"
assert_eq "$SANDBOX_SSH_PORT_MIN" "$first_pick" "the first of two back-to-back picks gets the bottom of the range"
assert_eq "$((SANDBOX_SSH_PORT_MIN + 1))" "$second_pick" \
	"a second pick made before the first's instance exists gets a different port"

sandbox_release_port "$first_pick"
assert_eq "no" "$([ -e "$port_lock_dir/$first_pick.lock" ] && echo yes || echo no)" \
	"sandbox_release_port removes this process's lock"
assert_eq "$SANDBOX_SSH_PORT_MIN" "$(sandbox_allocate_port)" "a released port can be picked again"

# A lock left by a spawn that died: its pid no longer runs.
reset_port_locks
sh -c 'exit 0' &
dead_pid=$!
wait "$dead_pid"
mkdir "$port_lock_dir/$SANDBOX_SSH_PORT_MIN.lock"
echo "$dead_pid" > "$port_lock_dir/$SANDBOX_SSH_PORT_MIN.lock/pid"
assert_eq "$SANDBOX_SSH_PORT_MIN" "$(sandbox_allocate_port)" "a stale lock from a dead spawn is reclaimed"
assert_eq "$$" "$(cat "$port_lock_dir/$SANDBOX_SSH_PORT_MIN.lock/pid")" "and the reclaimed lock now names this process"

# A lock held by another live process is left alone, and not released by us.
reset_port_locks
sleep 30 &
live_pid=$!
mkdir "$port_lock_dir/$SANDBOX_SSH_PORT_MIN.lock"
echo "$live_pid" > "$port_lock_dir/$SANDBOX_SSH_PORT_MIN.lock/pid"
assert_eq "$((SANDBOX_SSH_PORT_MIN + 1))" "$(sandbox_allocate_port)" "a live spawn's lock is skipped"
sandbox_release_port "$SANDBOX_SSH_PORT_MIN"
assert_eq "$live_pid" "$(cat "$port_lock_dir/$SANDBOX_SSH_PORT_MIN.lock/pid")" \
	"sandbox_release_port leaves another process's lock in place"
assert_eq "$SANDBOX_SSH_PORT_MIN" "$(sandbox_claimed_ports | sort -n | head -1)" \
	"sandbox_claimed_ports lists a live spawn's port"
kill "$live_pid" 2>/dev/null || true
wait "$live_pid" 2>/dev/null || true

# The SSH range gets the same bind probe as --ports: a port some unrelated
# host process holds is skipped, and not left locked.
reset_port_locks
sandbox_host_port_free() {
	[ "$1" != "$SANDBOX_SSH_PORT_MIN" ]
}
assert_eq "$((SANDBOX_SSH_PORT_MIN + 1))" "$(sandbox_allocate_port)" \
	"sandbox_allocate_port skips a port an unrelated host process has bound"
assert_eq "no" "$([ -e "$port_lock_dir/$SANDBOX_SSH_PORT_MIN.lock" ] && echo yes || echo no)" \
	"and doesn't leave that port locked"
sandbox_host_port_free() {
	return 0
}

reset_port_locks
limactl() {
	cat <<-EOF
	{"name":"task-a","status":"Running","sshLocalPort":$SANDBOX_SSH_PORT_MIN}
	{"name":"task-b","status":"Running","sshLocalPort":$((SANDBOX_SSH_PORT_MIN + 1))}
	EOF
}

with_sandboxes_port="$(sandbox_allocate_port)"
assert_eq "$((SANDBOX_SSH_PORT_MIN + 2))" "$with_sandboxes_port" "sandbox_allocate_port skips ports already claimed by running sandboxes"

reset_port_locks
unset -f limactl sandbox_host_port_free

# --- sandbox_allocate_ports ---

# Stub `sandbox_host_port_free` the same way `limactl` is stubbed above:
# shell functions are looked up before PATH, so this shadows the real
# OS-level bind probe for every test below unless a test overrides it
# itself. Defaults to "every port is free" so tests exercise only the
# Lima-claimed-port logic unless they explicitly simulate an OS-level
# collision.
sandbox_host_port_free() {
	return 0
}

limactl() {
	echo ""
}

no_sandboxes_ports="$(sandbox_allocate_ports "8000,5432")"
assert_eq "8000:8000
5432:5432" "$no_sandboxes_ports" \
	"sandbox_allocate_ports maps each guest port to that same host port when nothing claims it"

# Another running sandbox's SSH port *and* an existing port forward
# (config.portForwards[].hostPort) must both be skipped.
limactl() {
	cat <<-EOF
	{"name":"task-a","status":"Running","sshLocalPort":$SANDBOX_SSH_PORT_MIN,"config":{"portForwards":[{"guestPort":8000,"hostPort":8000}]}}
	EOF
}

with_forward_claimed="$(sandbox_allocate_ports "8000")"
assert_eq "8000:8001" "$with_forward_claimed" \
	"sandbox_allocate_ports scans upward from the guest port when that host port is already claimed by another running sandbox's port forward"

# An OS-level collision (some unrelated host process already bound to the
# guest port's own number) must be skipped too, even with no sandboxes
# running at all.
limactl() {
	echo ""
}
sandbox_host_port_free() {
	[ "$1" != "5432" ]
}

with_os_level_collision="$(sandbox_allocate_ports "5432")"
assert_eq "5432:5433" "$with_os_level_collision" \
	"sandbox_allocate_ports scans upward from the guest port when that host port is bound by an unrelated host process"

sandbox_host_port_free() {
	return 0
}

# EXTRA_RESERVED_PORTS (e.g. this same spawn's own just-allocated SSH port,
# which won't show up in `limactl list --json` until its VM is up) must
# also be skipped.
with_extra_reserved="$(sandbox_allocate_ports "8000" "8000")"
assert_eq "8000:8001" "$with_extra_reserved" \
	"sandbox_allocate_ports skips a port passed in as an extra reserved port"

# A port another in-flight spawn has locked (its SSH port, not yet in Lima).
mkdir "$port_lock_dir/8000.lock"
echo "$$" > "$port_lock_dir/8000.lock/pid"
assert_eq "8000:8001" "$(sandbox_allocate_ports "8000")" \
	"sandbox_allocate_ports skips a port an in-flight spawn has locked"
reset_port_locks

# Two guest ports in the *same* spawn must never collide with each other
# either, even before either is visible via `limactl list --json`.
same_call_ports="$(sandbox_allocate_ports "8000,8000")"
host_port_1="$(echo "$same_call_ports" | sed -n '1p' | cut -d: -f2)"
host_port_2="$(echo "$same_call_ports" | sed -n '2p' | cut -d: -f2)"
if [ -n "$host_port_1" ] && [ -n "$host_port_2" ] && [ "$host_port_1" != "$host_port_2" ]; then
	echo "PASS: sandbox_allocate_ports allocates distinct host ports for the same guest port requested twice in one call"
else
	echo "FAIL: sandbox_allocate_ports allocates distinct host ports for the same guest port requested twice in one call (got '$same_call_ports')"
	failures=$((failures + 1))
fi

# Simulates two sandboxes spawned "at the same time" both requesting the
# same guest port: once the first
# spawn's VM is up (so its forward shows up in `limactl list --json`), a
# second, independent sandbox_allocate_ports call for the same guest port
# must land on a different host port -- no collision.
first_spawn_mapping="$(sandbox_allocate_ports "8000")"
first_spawn_host_port="$(echo "$first_spawn_mapping" | cut -d: -f2)"

limactl() {
	cat <<-EOF
	{"name":"task-a","status":"Running","config":{"portForwards":[{"guestPort":8000,"hostPort":$first_spawn_host_port}]}}
	EOF
}

second_spawn_mapping="$(sandbox_allocate_ports "8000")"
second_spawn_host_port="$(echo "$second_spawn_mapping" | cut -d: -f2)"

if [ "$first_spawn_host_port" != "$second_spawn_host_port" ]; then
	echo "PASS: two sandboxes requesting the same guest port get different host ports once the first is running"
else
	echo "FAIL: two sandboxes requesting the same guest port get different host ports once the first is running (both got '$first_spawn_host_port')"
	failures=$((failures + 1))
fi

# The upward scan must give up once it reaches SANDBOX_FORWARD_PORT_SCAN_MAX
# rather than looping forever.
limactl() {
	echo ""
}
sandbox_host_port_free() {
	return 1
}

if SANDBOX_FORWARD_PORT_SCAN_MAX=8002 sandbox_allocate_ports "8000" >/dev/null 2>&1; then
	echo "FAIL: sandbox_allocate_ports errors once the scan reaches SANDBOX_FORWARD_PORT_SCAN_MAX"
	failures=$((failures + 1))
else
	echo "PASS: sandbox_allocate_ports errors once the scan reaches SANDBOX_FORWARD_PORT_SCAN_MAX"
fi

unset -f limactl sandbox_host_port_free

# --- sandbox_port_forwards_yaml ---

empty_forwards_yaml="$(sandbox_port_forwards_yaml "")"
assert_eq "" "$empty_forwards_yaml" "sandbox_port_forwards_yaml prints nothing for empty input"

forwards_yaml="$(sandbox_port_forwards_yaml "8000:60100
5432:60101")"
assert_eq "portForwards:
- guestPort: 8000
  hostPort: 60100
- guestPort: 5432
  hostPort: 60101" "$forwards_yaml" \
	"sandbox_port_forwards_yaml renders a portForwards YAML block, one list item per mapping"

# --- sandbox_port_forwards_yaml: template-contributed static fragment ---
#
# A directory template's port_forwards.yaml (e.g. an `ignore: true` rule
# suppressing Lima's own built-in "forward every guest port on 127.0.0.1"
# catch-all -- see lima-vm/lima#2901) must combine with --ports' own
# dynamic mappings into the SAME portForwards: list, and must still render
# even when there are no --ports mappings at all.

template_fragment_ignore="$(mktemp)"
cat > "$template_fragment_ignore" <<-'EOF'
	- guestPort: 6379
	  ignore: true
	EOF

assert_eq "portForwards:
- guestPort: 6379
  ignore: true" "$(sandbox_port_forwards_yaml "" "$template_fragment_ignore")" \
	"sandbox_port_forwards_yaml renders a template's static fragment even with no --ports mappings at all"

assert_eq "portForwards:
- guestPort: 8000
  hostPort: 60100
- guestPort: 6379
  ignore: true" "$(sandbox_port_forwards_yaml "8000:60100" "$template_fragment_ignore")" \
	"sandbox_port_forwards_yaml combines --ports' dynamic mappings and a template's static fragment in one portForwards: list"

assert_eq "" "$(sandbox_port_forwards_yaml "" "")" \
	"sandbox_port_forwards_yaml prints nothing when both mappings and the template fragment are empty"

nonexistent_fragment="$(mktemp -u)"
assert_eq "" "$(sandbox_port_forwards_yaml "" "$nonexistent_fragment")" \
	"sandbox_port_forwards_yaml prints nothing for a nonexistent template fragment path"

rm -f "$template_fragment_ignore"

# --- sandbox_render_lima_config ---

fixture_template="$(mktemp)"
cat > "$fixture_template" <<-'EOF'
ssh:
  localPort: __SANDBOX_SSH_PORT__

mounts:
- location: "__SANDBOX_WORKTREE_PATH__"
  mountPoint: "/workspace"
  writable: true
EOF

rendered="$(sandbox_render_lima_config "$fixture_template" 60099 /tmp/some-worktree '')"

case "$rendered" in
*60099*) echo "PASS: sandbox_render_lima_config substitutes the SSH port" ;;
*) echo "FAIL: sandbox_render_lima_config substitutes the SSH port"; failures=$((failures + 1)) ;;
esac

case "$rendered" in
*/tmp/some-worktree*) echo "PASS: sandbox_render_lima_config substitutes the worktree path" ;;
*) echo "FAIL: sandbox_render_lima_config substitutes the worktree path"; failures=$((failures + 1)) ;;
esac

case "$rendered" in
*AWS_PROFILE*) echo "FAIL: sandbox_render_lima_config omits the env stanza when AWS_PROFILE is empty"; failures=$((failures + 1)) ;;
*) echo "PASS: sandbox_render_lima_config omits the env stanza when AWS_PROFILE is empty" ;;
esac

rendered_with_profile="$(sandbox_render_lima_config "$fixture_template" 60099 /tmp/some-worktree work-sso)"

case "$rendered_with_profile" in
*'AWS_PROFILE: "work-sso"'*) echo "PASS: sandbox_render_lima_config passes through a non-empty AWS_PROFILE" ;;
*) echo "FAIL: sandbox_render_lima_config passes through a non-empty AWS_PROFILE"; failures=$((failures + 1)) ;;
esac

fixture_template_dotfiles="$(mktemp)"
cat > "$fixture_template_dotfiles" <<-'EOF'
mounts:
- location: "__SANDBOX_DOTFILES_PATH__"
  mountPoint: "{{.Home}}/dotfiles"
  writable: false
EOF

rendered_with_dotfiles="$(sandbox_render_lima_config "$fixture_template_dotfiles" 60099 /tmp/some-worktree '' /tmp/some-dotfiles-checkout)"

case "$rendered_with_dotfiles" in
*/tmp/some-dotfiles-checkout*) echo "PASS: sandbox_render_lima_config substitutes the dotfiles repo path" ;;
*) echo "FAIL: sandbox_render_lima_config substitutes the dotfiles repo path"; failures=$((failures + 1)) ;;
esac

fixture_template_gitdir="$(mktemp)"
cat > "$fixture_template_gitdir" <<-'EOF'
mounts:
- location: "__SANDBOX_REPO_GITDIR__"
  mountPoint: "__SANDBOX_REPO_GITDIR__"
  writable: true
EOF

rendered_with_gitdir="$(sandbox_render_lima_config "$fixture_template_gitdir" 60099 /tmp/some-worktree '' '' /tmp/some-repo/.git)"

case "$rendered_with_gitdir" in
*/tmp/some-repo/.git*) echo "PASS: sandbox_render_lima_config substitutes the repo git-common-dir path" ;;
*) echo "FAIL: sandbox_render_lima_config substitutes the repo git-common-dir path"; failures=$((failures + 1)) ;;
esac

# --- sandbox_render_lima_config: paths with sed-special characters ---
#
# The paths go into a sed replacement, where `&` means "the matched text",
# `|` is the delimiter used here, and `\` starts an escape. Each must land in
# the rendered config literally.

fixture_template_all_paths="$(mktemp)"
cat > "$fixture_template_all_paths" <<-'EOF'
worktree: __SANDBOX_WORKTREE_PATH__
dotfiles: __SANDBOX_DOTFILES_PATH__
gitdir: __SANDBOX_REPO_GITDIR__
EOF

awkward_worktree='/Users/me/src/R&D/x|y\z-worktree-task'
awkward_dotfiles='/Users/me/a&b|c\d/dotfiles'
awkward_gitdir='/Users/me/src/R&D/x|y\z/.git'

if rendered_awkward="$(sandbox_render_lima_config "$fixture_template_all_paths" 60099 "$awkward_worktree" '' "$awkward_dotfiles" "$awkward_gitdir" 2>&1)"; then
	echo "PASS: sandbox_render_lima_config renders paths containing &, | and \\"
else
	echo "FAIL: sandbox_render_lima_config renders paths containing &, | and \\ (got: $rendered_awkward)"
	failures=$((failures + 1))
fi

assert_eq "worktree: $awkward_worktree
dotfiles: $awkward_dotfiles
gitdir: $awkward_gitdir" "$rendered_awkward" \
	"sandbox_render_lima_config substitutes paths containing &, | and \\ literally"

assert_eq 'a\&b\|c\\d' "$(sandbox_sed_replacement_escape 'a&b|c\d')" \
	"sandbox_sed_replacement_escape escapes &, | and \\"

rm -f "$fixture_template" "$fixture_template_dotfiles" "$fixture_template_gitdir" "$fixture_template_all_paths"

# --- sandbox_render_lima_config: template provisioning ---

fixture_template_base="$(mktemp)"
cat > "$fixture_template_base" <<-'EOF'
	provision:
	- mode: system
	  script: |
	    echo "base provisioning"
	__SANDBOX_BASE_PROVISION__
	EOF

fixture_base_template="$(mktemp)"
cat > "$fixture_base_template" <<-'EOF'
	- mode: system
	  script: |
	    echo "FIXTURE_BASE_TEMPLATE_CONTENT"
	EOF

rendered_with_base="$(sandbox_render_lima_config "$fixture_template_base" 60099 /tmp/some-worktree '' '' '' "$fixture_base_template")"

case "$rendered_with_base" in
*FIXTURE_BASE_TEMPLATE_CONTENT*) echo "PASS: sandbox_render_lima_config splices the selected template's provisioning into the output" ;;
*) echo "FAIL: sandbox_render_lima_config splices the selected template's provisioning into the output"; failures=$((failures + 1)) ;;
esac

case "$rendered_with_base" in
*__SANDBOX_BASE_PROVISION__*) echo "FAIL: sandbox_render_lima_config removes the __SANDBOX_BASE_PROVISION__ placeholder"; failures=$((failures + 1)) ;;
*) echo "PASS: sandbox_render_lima_config removes the __SANDBOX_BASE_PROVISION__ placeholder" ;;
esac

fixture_base_template_empty="$(mktemp)"

rendered_with_none="$(sandbox_render_lima_config "$fixture_template_base" 60099 /tmp/some-worktree '' '' '' "$fixture_base_template_empty")"

case "$rendered_with_none" in
*__SANDBOX_BASE_PROVISION__*) echo "FAIL: sandbox_render_lima_config's 'none' template (empty file) still removes the placeholder"; failures=$((failures + 1)) ;;
*) echo "PASS: sandbox_render_lima_config's 'none' template (empty file) still removes the placeholder" ;;
esac

assert_eq "provision:
- mode: system
  script: |
    echo \"base provisioning\"" "$rendered_with_none" \
	"sandbox_render_lima_config's 'none' template yields the same output as no base provisioning at all"

rm -f "$fixture_template_base" "$fixture_base_template" "$fixture_base_template_empty"

# --- sandbox_render_lima_config: --ports port-forward splicing ---

fixture_template_ports="$(mktemp)"
cat > "$fixture_template_ports" <<-'EOF'
	ssh:
	  localPort: __SANDBOX_SSH_PORT__

	__SANDBOX_PORT_FORWARDS__

	mounts: []
	EOF

rendered_with_ports="$(sandbox_render_lima_config "$fixture_template_ports" 60099 /tmp/some-worktree '' '' '' '' "8000:60100
5432:60101")"

case "$rendered_with_ports" in
*'portForwards:'*'guestPort: 8000'*'hostPort: 60100'*'guestPort: 5432'*'hostPort: 60101'*)
	echo "PASS: sandbox_render_lima_config splices the --ports mapping into a portForwards YAML block" ;;
*)
	echo "FAIL: sandbox_render_lima_config splices the --ports mapping into a portForwards YAML block (got: $rendered_with_ports)"
	failures=$((failures + 1)) ;;
esac

case "$rendered_with_ports" in
*__SANDBOX_PORT_FORWARDS__*) echo "FAIL: sandbox_render_lima_config removes the __SANDBOX_PORT_FORWARDS__ placeholder"; failures=$((failures + 1)) ;;
*) echo "PASS: sandbox_render_lima_config removes the __SANDBOX_PORT_FORWARDS__ placeholder" ;;
esac

rendered_without_ports="$(sandbox_render_lima_config "$fixture_template_ports" 60099 /tmp/some-worktree '' '' '' '' '')"

case "$rendered_without_ports" in
*portForwards*) echo "FAIL: sandbox_render_lima_config renders no portForwards key when --ports is omitted"; failures=$((failures + 1)) ;;
*) echo "PASS: sandbox_render_lima_config renders no portForwards key when --ports is omitted" ;;
esac

assert_eq "ssh:
  localPort: 60099


mounts: []" "$rendered_without_ports" \
	"sandbox_render_lima_config with no --ports mapping just drops the placeholder line"

# --- sandbox_render_lima_config: a directory template's port_forwards.yaml ---

fixture_port_forwards_fragment="$(mktemp)"
cat > "$fixture_port_forwards_fragment" <<-'EOF'
	- guestPort: 6379
	  ignore: true
	EOF

rendered_with_template_forwards_no_ports="$(sandbox_render_lima_config "$fixture_template_ports" 60099 /tmp/some-worktree '' '' '' '' '' '' "$fixture_port_forwards_fragment")"

case "$rendered_with_template_forwards_no_ports" in
*'portForwards:'*'guestPort: 6379'*'ignore: true'*)
	echo "PASS: a directory template's port_forwards.yaml renders a portForwards: block even with --ports omitted entirely" ;;
*)
	echo "FAIL: a directory template's port_forwards.yaml renders a portForwards: block even with --ports omitted entirely (got: $rendered_with_template_forwards_no_ports)"
	failures=$((failures + 1)) ;;
esac

rendered_with_both="$(sandbox_render_lima_config "$fixture_template_ports" 60099 /tmp/some-worktree '' '' '' '' "8000:60100" '' "$fixture_port_forwards_fragment")"

case "$rendered_with_both" in
*'portForwards:'*'guestPort: 8000'*'hostPort: 60100'*'guestPort: 6379'*'ignore: true'*)
	echo "PASS: --ports' dynamic mapping and a directory template's port_forwards.yaml combine into one portForwards: list" ;;
*)
	echo "FAIL: --ports' dynamic mapping and a directory template's port_forwards.yaml combine into one portForwards: list (got: $rendered_with_both)"
	failures=$((failures + 1)) ;;
esac

python3 -c "
import yaml
d = yaml.safe_load('''$rendered_with_both''')
assert len(d['portForwards']) == 2, d['portForwards']
print('OK')
" && echo "PASS: the combined portForwards: block parses as one valid YAML list, not two colliding keys" \
	|| { echo "FAIL: the combined portForwards: block parses as one valid YAML list, not two colliding keys"; failures=$((failures + 1)); }

rm -f "$fixture_port_forwards_fragment" "$fixture_template_ports"

# --- the real lima-template.yaml splices every fragment in ---

real_provision="$(mktemp)"
printf -- '- mode: system\n  script: echo REAL_TEMPLATE_PROVISION\n' > "$real_provision"
real_mounts="$(mktemp)"
printf -- '- location: "/real-template-mount"\n  writable: false\n' > "$real_mounts"
rendered_real="$(sandbox_render_lima_config "$SANDBOX_DIR/lima-template.yaml" 60099 /tmp/some-worktree '' \
	/tmp/dotfiles /tmp/repo/.git "$real_provision" "8000:60100" "$real_mounts" '' yes)"
rm -f "$real_provision" "$real_mounts"

if printf '%s\n' "$rendered_real" | grep -v '^ *#' | grep -q '__SANDBOX_'; then
	echo "FAIL: rendering lima-template.yaml leaves no __SANDBOX_ placeholder behind"
	failures=$((failures + 1))
else
	echo "PASS: rendering lima-template.yaml leaves no __SANDBOX_ placeholder behind"
fi

printf '%s\n' "$rendered_real" | python3 -c "
import sys, yaml
d = yaml.safe_load(sys.stdin)
assert any('REAL_TEMPLATE_PROVISION' in item.get('script', '') for item in d['provision']), d['provision']
assert any(m['location'] == '/real-template-mount' for m in d['mounts']), d['mounts']
assert {'guestPort': 8000, 'hostPort': 60100} in d['portForwards'], d['portForwards']
" && echo "PASS: lima-template.yaml takes the template's provisioning, mounts and --ports forwards into its own lists" \
	|| { echo "FAIL: lima-template.yaml takes the template's provisioning, mounts and --ports forwards into its own lists"; failures=$((failures + 1)); }

# --- sandbox_render_lima_config: directory templates' extra mounts ---

. "$SANDBOX_DIR/lib/base_template.sh"

fixture_template_dir_base="$(mktemp)"
cat > "$fixture_template_dir_base" <<-'EOF'
	mounts:
	- location: "/existing/mount"
	  mountPoint: "/existing/mount"
	  writable: false
	__SANDBOX_BASE_MOUNTS__

	provision:
	- mode: system
	  script: |
	    echo "base provisioning"
	__SANDBOX_BASE_PROVISION__
	EOF

# A directory template with only provision.yaml (no mounts.yaml) must
# render identically to a flat-file template: its provisioning splices in,
# and the mounts: list gains no extra entries.

dir_template_provision_only="$(mktemp -d)"
cat > "$dir_template_provision_only/provision.yaml" <<-'EOF'
	- mode: system
	  script: |
	    echo "DIR_TEMPLATE_PROVISION_ONLY"
	EOF

resolved_provision_only="$(sandbox_base_template_provision_path "$dir_template_provision_only")"
resolved_mounts_absent="$(sandbox_base_template_mounts_path "$dir_template_provision_only")"

rendered_dir_provision_only="$(sandbox_render_lima_config "$fixture_template_dir_base" 60099 /tmp/some-worktree '' '' '' "$resolved_provision_only" '' "$resolved_mounts_absent")"
rendered_flat_equivalent="$(sandbox_render_lima_config "$fixture_template_dir_base" 60099 /tmp/some-worktree '' '' '' "$resolved_provision_only" '' '')"

case "$rendered_dir_provision_only" in
*DIR_TEMPLATE_PROVISION_ONLY*) echo "PASS: a directory template's provision.yaml (no mounts.yaml) still splices its provisioning" ;;
*) echo "FAIL: a directory template's provision.yaml (no mounts.yaml) still splices its provisioning"; failures=$((failures + 1)) ;;
esac

case "$rendered_dir_provision_only" in
*__SANDBOX_BASE_MOUNTS__*) echo "FAIL: sandbox_render_lima_config removes the __SANDBOX_BASE_MOUNTS__ placeholder when no mounts fragment is given"; failures=$((failures + 1)) ;;
*) echo "PASS: sandbox_render_lima_config removes the __SANDBOX_BASE_MOUNTS__ placeholder when no mounts fragment is given" ;;
esac

mount_entry_count_provision_only="$(printf '%s\n' "$rendered_dir_provision_only" | grep -c '^- location:')"
assert_eq "1" "$mount_entry_count_provision_only" \
	"a directory template with only provision.yaml adds no extra mounts: entries"

assert_eq "$rendered_flat_equivalent" "$rendered_dir_provision_only" \
	"a directory template with only provision.yaml (no mounts.yaml) renders identically whether BASE_MOUNTS is empty-string or omitted"

# A directory template with both provision.yaml and mounts.yaml splices
# both: provisioning at __SANDBOX_BASE_PROVISION__, extra mount(s) at
# __SANDBOX_BASE_MOUNTS__.

dir_template_both="$(mktemp -d)"
cat > "$dir_template_both/provision.yaml" <<-'EOF'
	- mode: system
	  script: |
	    echo "DIR_TEMPLATE_BOTH_PROVISION"
	EOF
cat > "$dir_template_both/mounts.yaml" <<-'EOF'
	- location: "/host/extra"
	  mountPoint: "/guest/extra"
	  writable: false
	EOF

resolved_provision_both="$(sandbox_base_template_provision_path "$dir_template_both")"
resolved_mounts_both="$(sandbox_base_template_mounts_path "$dir_template_both")"

rendered_dir_both="$(sandbox_render_lima_config "$fixture_template_dir_base" 60099 /tmp/some-worktree '' '' '' "$resolved_provision_both" '' "$resolved_mounts_both")"

case "$rendered_dir_both" in
*DIR_TEMPLATE_BOTH_PROVISION*) echo "PASS: a directory template with both files splices its provisioning" ;;
*) echo "FAIL: a directory template with both files splices its provisioning"; failures=$((failures + 1)) ;;
esac

case "$rendered_dir_both" in
*'location: "/host/extra"'*'mountPoint: "/guest/extra"'*) echo "PASS: a directory template with both files splices its extra mount into the mounts: list" ;;
*) echo "FAIL: a directory template with both files splices its extra mount into the mounts: list (got: $rendered_dir_both)"; failures=$((failures + 1)) ;;
esac

mount_entry_count_both="$(printf '%s\n' "$rendered_dir_both" | grep -c '^- location:')"
assert_eq "2" "$mount_entry_count_both" \
	"a directory template with both files leaves the pre-existing mount plus exactly one extra mount entry"

# A directory template with only mounts.yaml (no provision.yaml) splices
# only the extra mount, no additional provision: item.

dir_template_mounts_only="$(mktemp -d)"
cat > "$dir_template_mounts_only/mounts.yaml" <<-'EOF'
	- location: "/host/mounts-only"
	  mountPoint: "/guest/mounts-only"
	  writable: false
	EOF

resolved_provision_mounts_only="$(sandbox_base_template_provision_path "$dir_template_mounts_only")"
resolved_mounts_mounts_only="$(sandbox_base_template_mounts_path "$dir_template_mounts_only")"

rendered_mounts_only="$(sandbox_render_lima_config "$fixture_template_dir_base" 60099 /tmp/some-worktree '' '' '' "$resolved_provision_mounts_only" '' "$resolved_mounts_mounts_only")"

case "$rendered_mounts_only" in
*'location: "/host/mounts-only"'*'mountPoint: "/guest/mounts-only"'*) echo "PASS: a directory template with only mounts.yaml splices its extra mount" ;;
*) echo "FAIL: a directory template with only mounts.yaml splices its extra mount (got: $rendered_mounts_only)"; failures=$((failures + 1)) ;;
esac

provision_item_count_mounts_only="$(printf '%s\n' "$rendered_mounts_only" | grep -c 'mode: system')"
assert_eq "1" "$provision_item_count_mounts_only" \
	"a directory template with only mounts.yaml adds no extra provision: item (just the base fixture's own one)"

case "$rendered_mounts_only" in
*DIR_TEMPLATE*) echo "FAIL: a directory template with only mounts.yaml adds no extra provision: item"; failures=$((failures + 1)) ;;
*) echo "PASS: a directory template with only mounts.yaml adds no extra provision: item" ;;
esac

rm -rf "$fixture_template_dir_base" "$dir_template_provision_only" "$dir_template_both" "$dir_template_mounts_only"

# --- a directory template's files manifest combines with its own provision.yaml ---
#
# No lima-template.yaml/sandbox_render_lima_config change needed for this:
# a `mode: data` entry is just another item in the same `provision:` list
# `mode: system` entries already live in, so the caller (pj-sbx-spawn)
# concatenates provision.yaml's content with
# sandbox_base_template_files_provision_yaml's generated output into one
# file *before* it ever reaches sandbox_render_lima_config's existing
# BASE_TEMPLATE argument -- proven here directly, without needing any new
# placeholder.

fixture_template_provision_only="$(mktemp)"
cat > "$fixture_template_provision_only" <<-'EOF'
	provision:
	- mode: system
	  script: |
	    echo "base provisioning"
	__SANDBOX_BASE_PROVISION__
	EOF

dir_template_with_files="$(mktemp -d)"
cat > "$dir_template_with_files/provision.yaml" <<-'EOF'
	- mode: system
	  script: |
	    echo "DIR_TEMPLATE_WITH_FILES_PROVISION"
	EOF

host_file_for_render_test="$(mktemp)"
printf 'credential file content\n' > "$host_file_for_render_test"
echo "$host_file_for_render_test:/guest/path/cred" > "$dir_template_with_files/files"

resolved_provision_with_files="$(sandbox_base_template_provision_path "$dir_template_with_files")"
resolved_files_manifest="$(sandbox_base_template_files_path "$dir_template_with_files")"

combined_provision_file="$(mktemp)"
cat "$resolved_provision_with_files" > "$combined_provision_file"
sandbox_base_template_files_provision_yaml "$resolved_files_manifest" >> "$combined_provision_file"

rendered_with_files="$(sandbox_render_lima_config "$fixture_template_provision_only" 60099 /tmp/some-worktree '' '' '' "$combined_provision_file")"

case "$rendered_with_files" in
*DIR_TEMPLATE_WITH_FILES_PROVISION*) echo "PASS: the combined splice still includes the directory template's own provision.yaml script" ;;
*) echo "FAIL: the combined splice still includes the directory template's own provision.yaml script"; failures=$((failures + 1)) ;;
esac

case "$rendered_with_files" in
*'mode: data'*'path: "/guest/path/cred"'*) echo "PASS: the combined splice includes the generated mode: data entry for the files manifest" ;;
*) echo "FAIL: the combined splice includes the generated mode: data entry for the files manifest (got: $rendered_with_files)"; failures=$((failures + 1)) ;;
esac

rendered_with_files_yaml_file="$(mktemp)"
sandbox_render_lima_config "$fixture_template_provision_only" 60099 /tmp/some-worktree '' '' '' "$combined_provision_file" > "$rendered_with_files_yaml_file"

python3 -c "
import yaml
d = yaml.safe_load(open('$rendered_with_files_yaml_file'))
items = d['provision']
assert len(items) == 3, items
assert items[0]['mode'] == 'system' and 'base provisioning' in items[0]['script']
assert items[1]['mode'] == 'system' and 'DIR_TEMPLATE_WITH_FILES_PROVISION' in items[1]['script']
assert items[2]['mode'] == 'data' and items[2]['path'] == '/guest/path/cred'
assert items[2]['content'] == 'credential file content\n', repr(items[2]['content'])
print('OK')
" && echo "PASS: the combined splice parses as valid YAML with the base script, template script, and data entry as three distinct provision: items in order" \
	|| { echo "FAIL: the combined splice parses as valid YAML with the base script, template script, and data entry as three distinct provision: items in order"; failures=$((failures + 1)); }

rm -f "$fixture_template_provision_only" "$host_file_for_render_test" "$combined_provision_file" "$rendered_with_files_yaml_file"
rm -rf "$dir_template_with_files"

# --- credential mounts in the real base template ---

template_file="$SANDBOX_DIR/lima-template.yaml"

for cred_path in '~/.config/gh' '~/.aws'; do
	if grep -qF "location: \"$cred_path\"" "$template_file"; then
		echo "PASS: lima-template.yaml mounts $cred_path"
	else
		echo "FAIL: lima-template.yaml mounts $cred_path"
		failures=$((failures + 1))
	fi
done

# ~/.claude and ~/.copilot are deliberately NOT host-mounted: almost
# everything under them is runtime-writable (transcripts, session state,
# caches), so a read-only mount fails with EROFS the moment either CLI
# runs. Auth/skills reach the guest a different way (forwarded oauth
# token, dotfiles-sync-agents) instead of a live mount.
for non_cred_path in '~/.claude' '~/.copilot'; do
	if grep -qF "location: \"$non_cred_path\"" "$template_file"; then
		echo "FAIL: lima-template.yaml does not mount $non_cred_path"
		failures=$((failures + 1))
	else
		echo "PASS: lima-template.yaml does not mount $non_cred_path"
	fi
done

if grep -qF 'location: "__SANDBOX_DOTFILES_PATH__"' "$template_file"; then
	echo "PASS: lima-template.yaml mounts the dotfiles repo itself"
else
	echo "FAIL: lima-template.yaml mounts the dotfiles repo itself"
	failures=$((failures + 1))
fi

if grep -qF 'location: "__SANDBOX_REPO_GITDIR__"' "$template_file" && grep -qF 'mountPoint: "__SANDBOX_REPO_GITDIR__"' "$template_file"; then
	echo "PASS: lima-template.yaml mounts the spawning repo's real git directory at the same absolute path"
else
	echo "FAIL: lima-template.yaml mounts the spawning repo's real git directory at the same absolute path"
	failures=$((failures + 1))
fi

# Exactly two mounts may be writable: the worktree itself, and the repo's
# real git directory (needed for any git command inside the worktree to
# work at all -- a linked worktree's `.git` file points at an absolute
# host path inside it).
# Every other mount must be explicitly read-only.
writable_true_count="$(grep -c 'writable: true' "$template_file")"
assert_eq "2" "$writable_true_count" "lima-template.yaml has exactly two writable:true mounts (the worktree and the repo git directory)"

if grep -qE '\.ssh|git-credential|GIT_' "$template_file"; then
	echo "FAIL: lima-template.yaml contains no git/SSH credential references"
	failures=$((failures + 1))
else
	echo "PASS: lima-template.yaml contains no git/SSH credential references"
fi

# --- sandbox_worktree_path: a sibling of the origin repo ---

assert_eq "/Users/me/src/fire-worktree-wtools-781" \
	"$(sandbox_worktree_path /Users/me/src/fire/.git wtools-781)" \
	"sandbox_worktree_path puts the worktree beside the origin repo as <repo>-worktree-<task>"

echo "$failures failure(s)"
[ "$failures" -eq 0 ]
