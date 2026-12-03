# workspace.sh
#
# Copies a repo's `<repo_name>.code-workspace` into a spawned worktree, so VS
# Code can open the sandboxed task directly. Meant to be sourced, not executed
# directly.

# sandbox_workspace_source_path REPO_ROOT
#
# Prints REPO_ROOT/<repo_name>.code-workspace (repo_name being
# `basename REPO_ROOT`) and returns 0 if that file exists. Prints nothing
# and returns 1 if it doesn't -- so callers can branch on presence.
sandbox_workspace_source_path() {
	repo_root="$1"
	repo_name="$(basename "$repo_root")"
	candidate="$repo_root/$repo_name.code-workspace"

	if [ -f "$candidate" ]; then
		echo "$candidate"
		return 0
	fi

	return 1
}

# sandbox_workspace_write SOURCE_PATH REPO_ROOT WORKTREE_PATH
#
# Writes SOURCE_PATH into WORKTREE_PATH (overwriting any tracked copy) and
# prints the path written. Absolute `folders[].path` entries at or under
# REPO_ROOT are rewritten to the same place under WORKTREE_PATH; anything else
# is left alone, and a file needing no rewrite is copied byte-for-byte.
sandbox_workspace_write() {
	source_path="$1"
	repo_root="$2"
	worktree_path="$3"
	dest_path="$worktree_path/$(basename "$source_path")"

	python3 -c '
import json, os, sys

source_path, repo_root, worktree_path = sys.argv[1], sys.argv[2], sys.argv[3]

with open(source_path) as f:
    raw = f.read()

data = json.loads(raw)
changed = False

for folder in data.get("folders", []):
    path = folder.get("path")
    if path is None or not os.path.isabs(path):
        continue
    if path != repo_root and not path.startswith(repo_root + os.sep):
        continue
    folder["path"] = worktree_path + path[len(repo_root):]
    changed = True

sys.stdout.write(json.dumps(data, indent=2) + "\n" if changed else raw)
' "$source_path" "$repo_root" "$worktree_path" > "$dest_path"

	echo "$dest_path"
}
