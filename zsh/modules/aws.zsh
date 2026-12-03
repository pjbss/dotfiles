#!/bin/sh
# AWS CLI tab completion. aws-cli v2 ships its own completer binary
# (aws_completer), which needs zsh's bashcompinit shim. No-op if it isn't
# installed. The active $AWS_PROFILE prompt segment is in
# zsh/prompt/functions.zsh.
if (( $+commands[aws_completer] )); then
  autoload -Uz bashcompinit && bashcompinit
  complete -C aws_completer aws
fi
