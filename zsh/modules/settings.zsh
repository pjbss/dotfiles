#!/bin/sh
# automatically enter directories without cd
setopt auto_cd

#use vim as an editor
export  EDITOR=vim

# history: keep a large history file, write each command to it as soon as it
# runs (with its start time and duration), and skip consecutive duplicates.
# zsh saves no history without HISTFILE and SAVEHIST, and macOS's /etc/zshrc
# sets SAVEHIST to only 1000, so both are set here.
HISTFILE=${HISTFILE:-$HOME/.zsh_history}
HISTSIZE=50000
SAVEHIST=50000
setopt hist_ignore_dups
setopt inc_append_history
setopt extended_history

# automatically pushd
setopt auto_pushd
export dirstacksize=5

# try to correct command line spelling
setopt CORRECT CORRECT_ALL

# enable extended globbing
setopt EXTENDED_GLOB

# load colors
autoload colors; colors;
