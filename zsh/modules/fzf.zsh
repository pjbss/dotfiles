#!/bin/sh
# fzf key bindings and completion, from fzf's own zsh integration
# (`fzf --zsh`). No-op if fzf isn't installed (install.sh installs it), or if
# the installed fzf predates `--zsh` (added in fzf 0.48; some distro packages
# are older).
#
# Also requires a real controlling terminal (-t 0): fzf's generated init
# guards its key-bindings on `[[ -o interactive ]]` alone, but a shell can be
# forced interactive (e.g. `zsh -i -c ...`, as some tooling does) without a
# tty attached. In that case `-o interactive` is true but there's nothing
# for zle to bind to, and `zle -N` throws "can't change option: zle".
if (( $+commands[fzf] )) && [[ -t 0 ]]; then
  fzf_zsh_init="$(fzf --zsh 2> /dev/null)"
  [[ -n "$fzf_zsh_init" ]] && eval "$fzf_zsh_init"
  unset fzf_zsh_init
fi
