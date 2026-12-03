#!/bin/sh
alias reload!='. ~/.zshrc'

# sync the system clock now
if [[ "$OSTYPE" == darwin* ]]; then
  alias time!='sudo sntp -sS time.apple.com'
else
  alias time!='sudo ntpdate pool.ntp.org'
fi
