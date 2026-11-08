#!/bin/bash
# linux: opens a Linux shell (Alpine's busybox ash) under Renguin, or runs one
# Linux command line in it.
#
#     linux                      an interactive Linux shell
#     linux ls -l /etc           one command, found in the Linux root's PATH
#     linux 'ps | grep sh'       a whole shell command line
#
# Inside the shell, absolute paths are looked up in the Linux root first
# (so /etc, /bin, /usr are Linux's), and paths that don't exist there, such
# as /boot/home, are Haiku's own. "exit" returns to Haiku.
#
# Installed by tools/haiku-test-install.sh, which fills in the Linux root.

ROOT="${RENGUIN_LINUX_ROOT:-@LINUX_ROOT@}"
BUSYBOX="$ROOT/bin/busybox"

if [ ! -x "$BUSYBOX" ]; then
	echo "linux: no Linux userland in $ROOT" >&2
	echo "Install one with haiku-test-install.sh (it installs Alpine)." >&2
	exit 1
fi

# A Linux environment: Linux PATH and shell; keep the terminal settings and
# the home directory.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export SHELL=/bin/sh
export TERM="${TERM:-xterm-256color}"
export HOME="${HOME:-/boot/home}"
export ENV=
export PS1='\[\e[1;32m\]linux\[\e[0m\]:\w\$ '
unset LIBRARY_PATH ADDON_PATH BE_HOST_CPU

# busybox picks the applet from argv[0]; "-sh" makes a login shell, which
# reads Alpine's /etc/profile.
if [ $# = 0 ]; then
	exec -a -sh "$BUSYBOX"
elif [ $# = 1 ]; then
	exec -a sh "$BUSYBOX" -c "$1"
else
	exec -a sh "$BUSYBOX" -c 'exec "$@"' sh "$@"
fi
