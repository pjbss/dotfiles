#!/bin/sh
# The machine name shown in the prompt: the contents of ~/.box-name if it
# exists, otherwise the short hostname. Read once, when this file is sourced.
if [[ -f ~/.box-name ]]; then
  _prompt_box_name=$(<~/.box-name)
else
  _prompt_box_name=${HOST%%.*}
fi

# Runs before each prompt and records the current repo's git dir (empty
# outside a repo), so the git segments below skip running git at all outside
# a repo and share this one lookup inside one.
function _git_prompt_precmd() {
  _git_prompt_git_dir=$(git rev-parse --absolute-git-dir 2> /dev/null)
}
autoload -Uz add-zsh-hook
add-zsh-hook precmd _git_prompt_precmd

# Succeeds inside a git repo. Does the precmd lookup itself when a segment is
# called before any prompt has been drawn.
function _git_prompt_in_repo() {
  (( ${+_git_prompt_git_dir} )) || _git_prompt_precmd
  [[ -n "$_git_prompt_git_dir" ]]
}

# Shows the current branch and a dirty marker. No-op outside a git repo and
# on a detached HEAD.
function git_prompt_info() {
  _git_prompt_in_repo || return
  local ref
  ref=$(git symbolic-ref HEAD 2> /dev/null) || return
  echo "$ZSH_THEME_GIT_PROMPT_PREFIX${ref#refs/heads/}$(parse_git_dirty)$ZSH_THEME_GIT_PROMPT_SUFFIX"
}

# Echoes the dirty marker if the working tree has changes, including
# untracked files. Changes inside a submodule's own working tree don't count.
function parse_git_dirty() {
  if [[ -n $(git status -s --ignore-submodules=dirty 2> /dev/null) ]]; then
    echo "$ZSH_THEME_GIT_PROMPT_DIRTY"
  else
    echo "$ZSH_THEME_GIT_PROMPT_CLEAN"
  fi
}

# Shows the name of the current git worktree. No-op outside a git repo, and
# when there's only the one (primary) worktree.
function git_prompt_worktree_name() {
  _git_prompt_in_repo || return
  local git_dir="$_git_prompt_git_dir" name
  if [[ "$git_dir" == */worktrees/* ]]; then
    name="${git_dir##*/worktrees/}"
  else
    local -a linked
    linked=("$git_dir"/worktrees/*(N/))
    (( ${#linked} )) || return
    name=$(git rev-parse --show-toplevel 2> /dev/null)
    name="${name:t}"
  fi
  [[ -z "$name" ]] && return
  echo "$ZSH_THEME_GIT_PROMPT_WORKTREE_PREFIX$name$ZSH_THEME_GIT_PROMPT_WORKTREE_SUFFIX"
}

# Shows ahead/behind commit counts vs. the current branch's upstream. No-op
# outside a git repo, when there's no upstream configured, and when the
# branch is even with its upstream.
function git_prompt_ahead_behind() {
  _git_prompt_in_repo || return
  local counts behind ahead
  counts=$(git rev-list --left-right --count '@{upstream}...HEAD' 2> /dev/null) || return
  read -r behind ahead <<< "$counts"
  [[ -z "$behind" || -z "$ahead" ]] && return
  local out=""
  [[ "$ahead" -gt 0 ]] && out="${out}$ZSH_THEME_GIT_PROMPT_AHEAD$ahead"
  [[ "$behind" -gt 0 ]] && out="${out}$ZSH_THEME_GIT_PROMPT_BEHIND$behind"
  [[ -z "$out" ]] && return
  echo "$ZSH_THEME_GIT_PROMPT_AHEAD_BEHIND_PREFIX$out$ZSH_THEME_GIT_PROMPT_AHEAD_BEHIND_SUFFIX"
}

# Shows the active Python virtualenv (basename of $VIRTUAL_ENV), or, if no
# virtualenv is active, the active pyenv version. No-op when neither is
# active, when pyenv isn't installed, or when pyenv reports "system".
function python_prompt_info() {
  local name
  if [[ -n "$VIRTUAL_ENV" ]]; then
    name=$(basename "$VIRTUAL_ENV")
  elif command -v pyenv &> /dev/null; then
    name=$(pyenv version-name 2> /dev/null)
    [[ "$name" == "system" ]] && return
  fi
  [[ -z "$name" ]] && return
  echo "$ZSH_THEME_PYTHON_PROMPT_PREFIX$name$ZSH_THEME_PYTHON_PROMPT_SUFFIX"
}

# Shows the active $AWS_PROFILE. No-op when unset.
function aws_prompt_info() {
  [[ -z "$AWS_PROFILE" ]] && return
  echo "$ZSH_THEME_AWS_PROMPT_PREFIX$AWS_PROFILE$ZSH_THEME_AWS_PROMPT_SUFFIX"
}

# Shows an icon when the shell is inside an SSH session. No-op otherwise.
function ssh_prompt_info() {
  [[ -z "$SSH_CONNECTION$SSH_TTY" ]] && return
  echo "$ZSH_THEME_SSH_PROMPT_PREFIX$ZSH_THEME_SSH_PROMPT_ICON$ZSH_THEME_SSH_PROMPT_SUFFIX"
}
