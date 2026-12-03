#!/bin/sh
# pj-hook-guard-bash.sh
#
# PreToolUse hook. Refuses tool calls that reach outside the work the agent was
# actually asked to do. Exit 2 blocks the call and hands the message on stderr
# back to the model, so it gets a chance to do the right thing instead.
#
# This is defense in depth, and it is important to be honest about where it
# sits. Inside a sandbox the guest has passwordless sudo, so anything running
# in there could disable this hook outright -- which is precisely why the load
# bearing control is the *host-side* integrity check (sandbox/lib/gitdir_guard.
# sh, `pj-sbx-verify`) that runs where the guest cannot reach it. What this
# buys is that the accidental path -- a confused agent, or a prompt injection
# sitting in a file it was told to read -- stops being one command wide.
#
# Two enforcement levels, because a rule that makes ordinary host work
# impossible gets switched off and then protects nothing:
#
#   Everywhere, including the host:
#     - running install.sh without overriding $HOME (it symlinks into the home
#       directory; it must only ever be exercised against a scratch one)
#     - a recursive rm (-r/-R/--recursive, with or without -f) against $HOME,
#       ~ or /
#
#   Inside a sandbox, and on the host during a pj-run-issues run
#   (PJ_RUN_ISSUES=1):
#     - publishing a stack: gh stack submit, push, sync, merge, link, unstack
#       (and delete, unstack's alias; local stack work -- init, add, top,
#       checkout, view, rebase -- is fine)
#     - opening or merging a pull request: gh pr create, gh pr merge
#
#   Inside a sandbox only (/etc/pj-sandbox present, written at spawn time):
#     - writing anywhere outside /workspace
#     - any write under the mounted host git directory -- files there run on
#       the *host* (hooks/, core.hooksPath, filter.*.clean, ext:: remotes)
#     - git push, and git remote add/set-url
#     - sudo
#     - piping a download straight into a shell
#
# Bash commands are matched on what would actually run, not on the command
# text: the command is split into simple commands at ; & && || | newlines,
# ( ) and $( ) / backticks (best effort -- heredoc bodies and comments are
# skipped), each is shlex-split, and leading VAR=val assignments (recorded as
# that command's environment) and wrappers (env, sudo, command, exec, nohup,
# nice, time) are peeled off before argv[0] is looked at. `sh -c`/`bash -c`
# and `eval` strings are analysed the same way, recursively. So
# `cat install.sh` is fine and `x; sudo id` is not.
#
# Write/Edit/NotebookEdit paths (file_path, or notebook_path) are normalised
# -- `..` collapsed and the parent directory's symlinks resolved -- before the
# /workspace check, so `/workspace/../etc/x` is outside /workspace.
#
# All of the analysis is one python3 invocation reading the hook payload on
# stdin; python3 is already a hard dependency of the guest bootstrap and of
# sandbox/lib/workspace.sh. The hook fails closed: no python3, a payload that
# isn't JSON, or any error in the analysis refuses the call (exit 2) rather
# than letting it through unchecked.

set -u

if ! command -v python3 >/dev/null 2>&1; then
	echo "pj-hook-guard-bash: python3 is not installed, so this tool call can't be checked and is refused. Install python3 to unblock Bash/Write/Edit." >&2
	exit 2
fi

# The payload stays on stdin for python3; the script arrives on fd 3. -I keeps
# PYTHON* variables and user site-packages out of the guard.
#
# The sandbox marker path is overridable (PJ_SANDBOX_MARKER) so both rule sets
# can be tested -- /etc/pj-sandbox can't be created in a unit test.
rc=0
python3 -I /dev/fd/3 3<<'PY' || rc=$?
import json, os, posixpath, re, shlex, sys
from fnmatch import fnmatchcase

PREFIX = "pj-hook-guard-bash: "


def deny(message):
    sys.stderr.write(PREFIX + message + "\n")
    sys.exit(2)


try:
    payload = json.load(sys.stdin)
    if not isinstance(payload, dict):
        raise ValueError("payload is not a JSON object")
except Exception as error:
    deny("could not parse the hook payload (%s), so this call is refused rather than let through unchecked." % error)

IN_SANDBOX = os.path.isfile(os.environ.get("PJ_SANDBOX_MARKER") or "/etc/pj-sandbox")
LOOP_RUN = os.environ.get("PJ_RUN_ISSUES", "") == "1"

SHELLS = {"sh", "bash", "zsh", "dash", "ksh"}
ASSIGNMENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
REDIRECT = re.compile(r"^[0-9]*(>>?|<<?<?|>&|<&|&>>?|>\|)")
SUBST_PLACEHOLDER = "__PJ_SUBST__"

# --- splitting ---------------------------------------------------------------


def split_commands(text):
    """Split shell text into simple commands.

    Returns a list of (separator_before, command_text). Quote-aware; $( ) and
    backtick bodies come out as their own commands, leaving a placeholder word
    in the enclosing one. Heredoc bodies and # comments are dropped.
    """
    commands = []
    stack = []  # enclosing (buffer, quote, kind, separator) for $( and `
    buf, quote, kind, sep = [], None, None, ""
    heredocs = []
    i, n = 0, len(text)

    def flush(next_sep):
        nonlocal buf, sep
        body = "".join(buf).strip()
        if body:
            commands.append((sep, body))
        buf, sep = [], next_sep

    def at_word_start():
        return not buf or buf[-1] in " \t"

    while i < n:
        c = text[i]
        if quote == "'":
            buf.append(c)
            if c == "'":
                quote = None
            i += 1
            continue
        if c == "\\" and i + 1 < n:
            if text[i + 1] == "\n":
                i += 2
                continue
            buf.append(text[i:i + 2])
            i += 2
            continue
        if text.startswith("$(", i) and not text.startswith("$((", i):
            stack.append((buf, quote, kind, sep))
            buf, quote, kind, sep = [], None, "paren", ""
            i += 2
            continue
        if c == "`":
            if kind == "tick" and quote is None:
                flush("")
                buf, quote, kind, sep = stack.pop()
                buf.append(SUBST_PLACEHOLDER)
            else:
                stack.append((buf, quote, kind, sep))
                buf, quote, kind, sep = [], None, "tick", ""
            i += 1
            continue
        if quote == '"':
            buf.append(c)
            if c == '"':
                quote = None
            i += 1
            continue
        # Unquoted from here on.
        if c in "'\"":
            quote = c
            buf.append(c)
            i += 1
            continue
        if c == ")" and kind == "paren":
            flush("")
            buf, quote, kind, sep = stack.pop()
            buf.append(SUBST_PLACEHOLDER)
            i += 1
            continue
        if c == "#" and at_word_start():
            while i < n and text[i] != "\n":
                i += 1
            continue
        if text.startswith("<<<", i):
            buf.append("<<<")
            i += 3
            continue
        if text.startswith("<<", i):
            match = re.match(r"<<-?[ \t]*(['\"]?)([^\s'\";&|<>()]+)\1", text[i:])
            if match:
                heredocs.append(match.group(2))
                buf.append(match.group(0))
                i += len(match.group(0))
                continue
        if c == "\n":
            flush(";")
            i += 1
            for delimiter in heredocs:
                while i < n:
                    end = text.find("\n", i)
                    line = text[i:] if end < 0 else text[i:end]
                    i = n if end < 0 else end + 1
                    if line.strip() == delimiter:
                        break
            heredocs = []
            continue
        if c == "&" and ((buf and buf[-1] in "<>") or text.startswith("&>", i)):
            buf.append(c)
            i += 1
            continue
        if c in ";&|()":
            j = i
            while j < n and text[j] in ";&|":
                j += 1
            op = text[i:j] or c
            flush(op)
            i = max(j, i + 1)
            continue
        buf.append(c)
        i += 1

    while stack:
        flush("")
        buf, quote, kind, sep = stack.pop()
        buf.append(SUBST_PLACEHOLDER)
    flush("")
    return commands


def words(command_text):
    try:
        argv = shlex.split(command_text, comments=False, posix=True)
    except ValueError:
        argv = command_text.replace('"', " ").replace("'", " ").split()
    kept, skip_next = [], False
    for word in argv:
        if skip_next:
            skip_next = False
            continue
        match = REDIRECT.match(word)
        if match:
            # A bare operator ("2>", ">>", ">&") takes the next word as target.
            skip_next = match.end() == len(word)
            continue
        kept.append(word)
    return kept


# --- peeling assignments and wrappers -----------------------------------------

WRAPPER_OPTS_WITH_ARG = {
    "env": {"-u", "--unset", "-C", "--chdir", "-S", "--split-string"},
    "sudo": {"-u", "--user", "-g", "--group", "-C", "--close-from", "-D", "--chdir",
             "-h", "--host", "-p", "--prompt", "-r", "--role", "-t", "--type",
             "-U", "--other-user", "-T", "--command-timeout"},
    "doas": {"-u", "-C"},
    "exec": {"-a"},
    "nice": {"-n", "--adjustment"},
    "nohup": set(),
    "time": {"-f", "--format", "-o", "--output"},
    "command": set(),
    "builtin": set(),
}


def peel(argv, env):
    """Strip assignments and wrappers. Returns (argv, env, used_sudo)."""
    env = dict(env)
    used_sudo = False
    argv = list(argv)
    while argv:
        head = argv[0]
        if ASSIGNMENT.match(head):
            name, _, value = head.partition("=")
            env[name] = value
            argv.pop(0)
            continue
        name = posixpath.basename(head)
        if name not in WRAPPER_OPTS_WITH_ARG:
            break
        rest = argv[1:]
        if name == "command" and any(w in ("-v", "-V") for w in rest[:1]):
            break  # a lookup, not an execution
        if name in ("sudo", "doas"):
            used_sudo = True
        with_arg = WRAPPER_OPTS_WITH_ARG[name]
        while rest and rest[0].startswith("-") and rest[0] != "-":
            option = rest.pop(0)
            if option == "--":
                break
            if option in with_arg and rest:
                rest.pop(0)
        if name == "env":
            while rest and ASSIGNMENT.match(rest[0]):
                key, _, value = rest.pop(0).partition("=")
                env[key] = value
        argv = rest
    return argv, env, used_sudo


def first_operand(args):
    for word in args:
        if not word.startswith("-"):
            return word
    return None


def subcommand(args, with_arg=()):
    """First non-option word, skipping options listed as taking a value."""
    rest = list(args)
    while rest:
        word = rest.pop(0)
        if word == "--":
            return rest[0] if rest else None, rest[1:]
        if word.startswith("-"):
            if word in with_arg and rest:
                rest.pop(0)
            continue
        return word, rest
    return None, []


# --- rules --------------------------------------------------------------------

INSTALL_MSG = ("refusing to run install.sh without an explicit HOME= override -- it symlinks "
               "into the home directory. Use 'HOME=<scratch> ./install.sh', or "
               "dotfiles-test-install for a containerised run.")
RM_MSG = "refusing a recursive delete of the home directory or filesystem root."
STACK_MSG = ("refusing to publish a stack (gh stack submit/push/sync/merge/link/unstack/delete) "
             "from an agent -- publishing is the human's step. Build and commit the layers here; "
             "they get published from the host after reviewing them.")
PR_MSG = ("refusing to open or merge a pull request (gh pr create/merge) from an agent -- "
          "publishing is the human's step. Commit here; the pull request gets opened from the "
          "host after reviewing the work.")
PUSH_MSG = ("refusing 'git push' from inside a sandbox. Sandboxes deliberately hold no push "
            "credentials; commit here and push from the host after reviewing.")
REMOTE_MSG = ("refusing to change git remotes from inside a sandbox -- a remote url is an "
              "execution primitive (see ext::).")
SUDO_MSG = ("refusing 'sudo' from inside a sandbox. Everything the task needs is reachable as "
            "the regular user; if it genuinely isn't, that belongs in the --template "
            "provisioning template, not in an agent's shell command.")
PIPE_MSG = "refusing to pipe a download straight into a shell. Fetch it, read it, then run it."

STACK_PUBLISHING = {"submit", "push", "sync", "merge", "link", "unstack", "delete"}
GIT_OPTS_WITH_ARG = {"-C", "-c", "--git-dir", "--work-tree", "--namespace",
                     "--super-prefix", "--config-env", "--exec-path"}


def is_root_or_home(target):
    home = os.environ.get("HOME", "")
    for spelling in ("${HOME}", "$HOME", "~"):
        if target == spelling or target.startswith(spelling + "/"):
            target = "/__PJ_HOME__" + target[len(spelling):]
            break
    if not target.startswith("/"):
        return False
    target = posixpath.normpath("/" + target.lstrip("/"))
    if target.endswith("/*"):
        target = target[:-2] or "/"
    target = posixpath.normpath("/" + target.lstrip("/"))
    candidates = {"/", "/__PJ_HOME__"}
    if home.startswith("/"):
        candidates.add(posixpath.normpath(home))
    return target in candidates


def check_rm(args):
    # Any recursive delete counts, with or without -f: `rm -r ~` prompts only
    # on write-protected files, so it still empties the home directory.
    recursive = False
    targets = []
    options_done = False
    for word in args:
        if not options_done and word == "--":
            options_done = True
        elif not options_done and word.startswith("--"):
            recursive |= word == "--recursive"
        elif not options_done and word.startswith("-") and len(word) > 1:
            recursive |= "r" in word or "R" in word
        else:
            targets.append(word)
    if recursive and any(is_root_or_home(t) for t in targets):
        deny(RM_MSG)


def shell_c_string(name, args):
    """The command string of `sh -c STRING` (or -ec, -lc, ...), else None."""
    if name not in SHELLS:
        return None
    for index, word in enumerate(args):
        if not word.startswith("-") or word.startswith("--"):
            return None
        if "c" in word[1:]:
            return args[index + 1] if index + 1 < len(args) else ""
    return None


def runs_install_sh(name, args):
    if name == "install.sh":
        return True
    if name in SHELLS and shell_c_string(name, args) is not None:
        return False  # the -c string is analysed as a command of its own
    if name in SHELLS or name in (".", "source"):
        script = first_operand(args)
        return script is not None and posixpath.basename(script) == "install.sh"
    return False


def check_command(argv, env, used_sudo, depth):
    if not argv:
        if used_sudo and IN_SANDBOX:
            deny(SUDO_MSG)
        return
    name = posixpath.basename(argv[0])
    args = argv[1:]

    # A -c string or eval'd text runs as shell code of its own.
    if depth < 5:
        inner = shell_c_string(name, args)
        if inner is not None:
            analyse(inner, env, depth + 1)
        elif name == "eval":
            analyse(" ".join(args), env, depth + 1)

    if runs_install_sh(name, args) and "HOME" not in env:
        deny(INSTALL_MSG)

    if name == "rm":
        check_rm(args)

    if IN_SANDBOX or LOOP_RUN:
        if name == "gh":
            group, rest = subcommand(args, {"-R", "--repo"})
            action, _ = subcommand(rest, {"-R", "--repo"})
            if group == "stack" and action in STACK_PUBLISHING:
                deny(STACK_MSG)
            if group == "pr" and action in ("create", "merge"):
                deny(PR_MSG)

    if not IN_SANDBOX:
        return

    if used_sudo or name in ("sudo", "doas"):
        deny(SUDO_MSG)
    if name == "git":
        sub, rest = subcommand(args, GIT_OPTS_WITH_ARG)
        if sub == "push":
            deny(PUSH_MSG)
        if sub == "remote":
            action, _ = subcommand(rest)
            if action in ("add", "set-url"):
                deny(REMOTE_MSG)


def analyse(text, inherited_env, depth=0):
    pipeline_has_download = False
    for separator, command_text in split_commands(text):
        argv, env, used_sudo = peel(words(command_text), inherited_env)
        name = posixpath.basename(argv[0]) if argv else ""
        in_pipe = separator in ("|", "|&")
        if IN_SANDBOX and in_pipe and pipeline_has_download and name in SHELLS \
                and shell_c_string(name, argv[1:]) is None:
            deny(PIPE_MSG)
        pipeline_has_download = (pipeline_has_download and in_pipe) or name in ("curl", "wget")
        check_command(argv, env, used_sudo, depth)


def normalised_path(path):
    cwd = payload.get("cwd") or "/"
    path = posixpath.normpath(posixpath.join(cwd, path))
    parent, leaf = posixpath.split(path)
    return path, posixpath.join(os.path.realpath(parent), leaf)


tool_name = payload.get("tool_name") or ""
tool_input = payload.get("tool_input") or {}

if tool_name == "Bash":
    analyse(str(tool_input.get("command") or ""), {})

elif tool_name in ("Write", "Edit", "NotebookEdit"):
    raw_path = tool_input.get("file_path") or tool_input.get("notebook_path") or ""
    if raw_path and IN_SANDBOX:
        paths = normalised_path(str(raw_path))
        # Checked before the general rule below. The host git directory is
        # mounted at its identical absolute host path, so it's already outside
        # /workspace and the general rule would catch it -- but this is the one
        # path where a write becomes *host* code execution, and saying so is
        # the difference between the model understanding the boundary and
        # trying a slightly different way round it.
        git_patterns = ("*/.git/hooks/*", "*/.git/config", "*/config.worktree",
                        "*/hooks/pre-commit", "*/hooks/post-commit")
        if any(fnmatchcase(p, pattern) for p in paths for pattern in git_patterns):
            deny("refusing to write to a git directory's hooks or config (tried: %s). That "
                 "directory is a host mount, and files in it run on the host, as the host user, "
                 "on the next host-side git command." % raw_path)
        allowed = ("/workspace", "/tmp", "/var/folders", "/private/tmp", "/private/var/folders")
        if not all(any(p == root or p.startswith(root + "/") for root in allowed) for p in paths):
            deny("refusing to write outside /workspace (tried: %s). A sandbox's job is the "
                 "worktree mounted there; everything else it can see is either a host mount or "
                 "throwaway VM state." % raw_path)

sys.exit(0)
PY
case "$rc" in
	0 | 2) exit "$rc" ;;
esac
echo "pj-hook-guard-bash: the guard's own analysis failed (python3 exited $rc), so this call is refused rather than let through unchecked." >&2
exit 2
