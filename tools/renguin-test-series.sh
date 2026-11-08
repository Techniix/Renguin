#!/bin/bash
# Runs the Renguin checks on Haiku in order, from the most basic up, and
# stops a level as soon as something it depends on is missing:
#
#   1. Setup        the module is installed, the patched kernel runs a
#                   first Linux program and loads the module
#   2. Test suite   the prebuilt test programs (run-tests.sh)
#   3. Userland     the Alpine Linux root is there and its busybox starts
#   4. Commands     everyday terminal commands, one by one
#   5. Shell        pipelines, scripts, job control basics, /proc tools
#
# Every check prints PASS, FAIL or SKIP. A summary and the Renguin lines
# from the system log go to ~/renguin-test-results.txt: send that file when
# reporting.
#
# Usage: renguin-test-series.sh [--level N] [--keep-going]
#   --level N      run only up to level N
#   --keep-going   don't stop after a failed level
#
# Environment (for testing this script elsewhere):
#   RENGUIN_LINUX_ROOT   the Linux root (default: Haiku's standard one)
#   RENGUIN_BUSYBOX      how to start busybox (default: $ROOT/bin/busybox)
#   RENGUIN_SKIP_SETUP=1 skip level 1 (not on Haiku)

ROOT=${RENGUIN_LINUX_ROOT:-/boot/system/non-packaged/compat/linux}
BUSYBOX=${RENGUIN_BUSYBOX:-$ROOT/bin/busybox}
HERE=$(cd "$(dirname "$0")" && pwd)
RESULTS="$HOME/renguin-test-results.txt"
MODULE=/boot/system/non-packaged/add-ons/kernel/personalities/renguin
SYSLOG=/var/log/syslog
LINUX_PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

MAX_LEVEL=5
KEEP_GOING=0
while [ $# -gt 0 ]; do
	case "$1" in
		--level) MAX_LEVEL=$2; shift ;;
		--level=*) MAX_LEVEL=${1#*=} ;;
		--keep-going) KEEP_GOING=1 ;;
		-h|--help) sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		*) echo "Unknown option: $1"; exit 2 ;;
	esac
	shift
done

PASSED=0; FAILED=0; SKIPPED=0
LEVEL_FAILED=0
FAILURES=""

: > "$RESULTS"
log() { printf '%s\n' "$*" | tee -a "$RESULTS"; }

# A time limit for each command, so a hang fails the check instead of
# stopping the run.
LIMIT=""
command -v timeout >/dev/null 2>&1 && LIMIT="timeout 30"

pass() { PASSED=$((PASSED + 1)); log "  PASS  $1"; }
fail() {
	FAILED=$((FAILED + 1)); LEVEL_FAILED=1
	FAILURES="$FAILURES
  $1"
	log "  FAIL  $1"
	[ -n "$2" ] && printf '%s\n' "$2" | head -5 | sed 's/^/          /' \
		| tee -a "$RESULTS"
}
skip() { SKIPPED=$((SKIPPED + 1)); log "  SKIP  $1"; }

# check NAME EXPECTED-REGEX COMMAND...: passes if the command exits 0 and
# its output (stdout and stderr) matches the extended regex (an empty regex:
# any output).
check() {
	local name=$1 want=$2
	shift 2
	# bb and lsh are expanded here (not shell functions) so that the time
	# limit can run them.
	case "$1" in
		bb) shift; set -- $BUSYBOX "$@" ;;
		lsh) set -- env PATH="$LINUX_PATH" $BUSYBOX sh -c "$2" ;;
	esac
	local out
	out=$($LIMIT "$@" 2>&1)
	local status=$?
	if [ $status = 0 ] && { [ -z "$want" ] \
			|| printf '%s\n' "$out" | grep -Eq -- "$want"; }; then
		pass "$name"
	else
		[ $status = 124 ] && out="(timed out) $out"
		fail "$name" "exit $status: $out"
	fi
}

# In checks, "bb APPLET ARGS" runs a busybox applet and "lsh 'COMMANDS'"
# runs commands in the Linux shell. The shell gets a Linux PATH so that it
# finds the Linux root's programs, not Haiku's.

begin_level() {
	LEVEL=$1
	LEVEL_FAILED=0
	log ""
	log "== Level $1: $2"
}

end_level() {
	if [ $LEVEL_FAILED = 1 ] && [ $KEEP_GOING = 0 ]; then
		log ""
		log "Level $LEVEL had failures; stopping here (--keep-going runs the rest)."
		finish
	fi
	[ "$LEVEL" -ge "$MAX_LEVEL" ] && finish
}

finish() {
	log ""
	log "== Summary: $PASSED passed, $FAILED failed, $SKIPPED skipped"
	[ -n "$FAILURES" ] && log "Failed:$FAILURES"
	if [ -r "$SYSLOG" ]; then
		{
			echo ""
			echo "== Renguin lines in the system log (last 60)"
			grep -i "renguin\|personalit" "$SYSLOG" | tail -60
		} >> "$RESULTS"
	fi
	log ""
	log "Results saved to $RESULTS"
	[ $FAILED = 0 ]
	exit $?
}

log "Renguin test series, $(date 2>/dev/null)"
log "System: $(uname -a 2>/dev/null)"
log "Linux root: $ROOT"

# --- Level 1 -----------------------------------------------------------------

begin_level 1 "Setup"
if [ -n "$RENGUIN_SKIP_SETUP" ]; then
	skip "setup checks (RENGUIN_SKIP_SETUP)"
else
	if [ "$(uname -s)" = Haiku ] && [ "$(uname -m)" = x86_64 ]; then
		pass "Haiku x86_64"
	else
		fail "Haiku x86_64" "this is $(uname -sm)"
	fi
	if [ -f "$MODULE" ]; then
		pass "module installed ($MODULE)"
	else
		fail "module installed" "missing: $MODULE (run haiku-test-install.sh)"
	fi
	# The kernel loads personality modules the first time it meets a
	# program it can't run natively, so start the smallest Linux program.
	if [ -x "$HERE/hello" ]; then
		out=$($LIMIT "$HERE/hello" 2>&1); status=$?
		if [ $status = 42 ] && [ "$out" = hello ]; then
			pass "first Linux program runs (hello: exit 42)"
		else
			hint="exit $status, output: $out"
			if [ -r "$SYSLOG" ] && ! grep -q "foreign personality" "$SYSLOG"; then
				hint="$hint
The system log has no 'foreign personality' lines: the running kernel is
probably not the patched one (did pkgman install haiku.hpkg, and did you
reboot?)."
			fi
			fail "first Linux program runs (hello)" "$hint"
		fi
	else
		skip "hello not next to this script"
	fi
	if [ -r "$SYSLOG" ] && grep -q "foreign personality: loaded .*renguin" \
			"$SYSLOG"; then
		pass "kernel loaded the module (system log)"
	else
		fail "kernel loaded the module (system log)" \
			"no 'foreign personality: loaded ... renguin' line in $SYSLOG"
	fi
fi
end_level

# --- Level 2 -----------------------------------------------------------------

begin_level 2 "Test suite (prebuilt programs)"
if [ -x "$HERE/run-tests.sh" ] && [ -f "$HERE/expected.txt" ]; then
	suite=$(cd "$HERE" && sh ./run-tests.sh . 2>&1)
	printf '%s\n' "$suite" | sed 's/^/    /' >> "$RESULTS"
	printf '%s\n' "$suite" | grep -E '^(PASS|FAIL)' | while read -r word name rest; do
		printf '  %-4s  %s\n' "$word" "${name%:}"
	done
	n_pass=$(printf '%s\n' "$suite" | grep -c '^PASS')
	n_fail=$(printf '%s\n' "$suite" | grep -c '^FAIL')
	PASSED=$((PASSED + n_pass))
	if [ "$n_fail" -gt 0 ]; then
		FAILED=$((FAILED + n_fail)); LEVEL_FAILED=1
		FAILURES="$FAILURES
$(printf '%s\n' "$suite" | grep '^FAIL' | sed 's/^FAIL /  test /')"
	fi
else
	skip "run-tests.sh not next to this script"
fi
end_level

# --- Level 3 -----------------------------------------------------------------

begin_level 3 "Linux userland"
if [ ! -e "$ROOT/bin/busybox" ] && [ -z "$RENGUIN_BUSYBOX" ]; then
	fail "Alpine root present" "no $ROOT/bin/busybox; install it with
haiku-test-install.sh (it does this unless --no-alpine)"
	end_level
fi
check "busybox starts (dynamic musl PIE)" '^hello$' bb echo hello
check "uname says Linux" '^Linux .* x86_64' bb uname -a
check "files come from the Linux root" '^[0-9]+\.[0-9]+' \
	bb cat /etc/alpine-release
check "shell runs a command" '^ok$' lsh 'echo ok'
end_level

# --- Level 4 -----------------------------------------------------------------

begin_level 4 "Everyday commands"
T=/tmp/renguin-series.$$
check "mkdir" '' bb mkdir -p $T/sub
check "touch, ls" 'a.txt' lsh "touch $T/a.txt && ls $T"
check "echo > file, cat" '^line one$' lsh "echo 'line one' > $T/a.txt && cat $T/a.txt"
check "append, wc -l" '^2$' lsh "echo 'line two' >> $T/a.txt && wc -l < $T/a.txt"
check "cp" '^line one' lsh "cp $T/a.txt $T/b.txt && head -1 $T/b.txt"
check "mv" 'c.txt' lsh "mv $T/b.txt $T/c.txt && ls $T"
check "ln -s, readlink" "a.txt\$" lsh "ln -s $T/a.txt $T/l && readlink $T/l"
check "chmod, stat" '^600$' lsh "chmod 600 $T/a.txt && stat -c %a $T/a.txt"
check "touch -d (utimensat)" '^2001-02-03 04:05:06' lsh "touch -d '2001-02-03 04:05:06' $T/c.txt && stat -c %y $T/c.txt"
check "ls -l" 'a\.txt' bb ls -l $T
check "ls -la /" 'etc' bb ls -la /
check "find" 'a\.txt' bb find $T -name 'a.*'
check "grep" '^line two$' bb grep two $T/a.txt
check "sed" '^LINE one$' bb sed 's/line/LINE/' $T/a.txt
check "awk" '^one$' bb awk 'NR==1 { print $2 }' $T/a.txt
check "sort, uniq" '^b$' lsh "printf 'b\na\nb\n' | sort | uniq | tail -1"
check "head, tail" '^3$' lsh "seq 1 5 | head -3 | tail -1"
check "cut, tr" '^B$' lsh "echo a:b:c | cut -d: -f2 | tr a-z A-Z"
check "xargs" '^3$' lsh "printf '1\n2\n3\n' | xargs -n1 echo | tail -1"
check "sha256sum" '^[0-9a-f]{64} ' bb sha256sum $T/a.txt
check "md5sum" '^[0-9a-f]{32} ' bb md5sum $T/a.txt
check "tar c/x" 'a\.txt' lsh "cd $T && tar cf $T/t.tar a.txt && mkdir -p x && tar xf t.tar -C x && ls x"
check "gzip, zcat" '^line one$' lsh "gzip -c $T/a.txt > $T/a.gz && zcat $T/a.gz | head -1"
check "dd" 'copied|records' bb dd if=/dev/zero of=$T/z bs=1024 count=4
check "du" "$T" bb du -s $T
check "df" '[0-9]+%' bb df $T
check "date" '^[0-9]{4}$' bb date +%Y
check "id" 'uid=[0-9]+' bb id
check "whoami / users" '.' bb id -un
check "env" 'PATH=' bb env
check "pwd" '/' bb pwd
check "sleep" '' bb sleep 0.2
check "rm -r" '^gone$' lsh "rm -r $T && test ! -e $T && echo gone"
end_level

# --- Level 5 -----------------------------------------------------------------

begin_level 5 "Shell, processes and /proc"
check "pipeline of 4" '^3$' lsh 'echo "a b c" | tr " " "\n" | grep -v x | wc -l'
check "command substitution" '^x=5$' lsh 'echo x=$(expr 2 + 3)'
check "exit status" '^1$' lsh 'false; echo $?'
check "subshell, wait" '^done$' lsh '(sleep 0.1; true) & wait; echo done'
check "script with a loop" '^15$' lsh 's=0; for i in 1 2 3 4 5; do s=$((s+i)); done; echo $s'
check "here-document" '^heredoc$' lsh 'cat <<EOF
heredoc
EOF'
check "signals: trap" '^trapped$' lsh 'trap "echo trapped" USR1; kill -USR1 $$; :'
check "kill a child" '^killed$' lsh 'sleep 5 & kill $!; wait $! 2>/dev/null; echo killed'
check "read from a pipe" '^got hi$' lsh 'echo hi | { read x; echo got $x; }'
check "/proc/self/stat" '^[0-9]+ \(' bb cat /proc/self/stat
check "/proc/cpuinfo" 'processor' bb grep -m1 processor /proc/cpuinfo
check "free (/proc/meminfo)" 'Mem:' bb free
check "uptime (/proc/uptime)" 'load average' bb uptime
check "ps (/proc listing)" 'PID' bb ps
check "top, one batch" 'PID' bb top -b -n 1
check "pidof / pgrep" '[0-9]' lsh 'sleep 2 & pgrep sleep; kill $! 2>/dev/null'
check "mount (/proc/mounts)" ' / ' bb mount
check "nproc" '^[0-9]+$' bb nproc
check "timeout (signals, wait)" '^(124|143)$' lsh 'timeout 1 sleep 5; echo $?'
check "stat -f (statfs)" 'Type' bb stat -f /
end_level
finish
