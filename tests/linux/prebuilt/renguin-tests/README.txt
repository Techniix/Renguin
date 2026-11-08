Renguin test programs (Linux x86-64, static), built and branded 2026-11-07
from Techniix/Renguin branch stage5-libc-dynamic. All pass on real Linux.

On Haiku with Renguin installed:
    cd renguin-tests
    ./renguin-test-series.sh  -> the ordered checks, level by level (it is
                                 copied here by haiku-test-install.sh)
    ./run-tests.sh .        -> expect "18 passed, 0 failed"
    ./libc hi               -> "hello from libc, argc=2 hi", exit status 3
    ./threads               -> "ok" (raw clone/futex threads)
    ./pthread               -> eight result lines, then "ok" (glibc threads)
    ./signals               -> "ok" (raw signal delivery and rt_sigreturn)
    ./libc-signals          -> eight result lines, then "ok" (glibc signals)
    ./libc-fs               -> fourteen result lines, then "ok" (file system
                               calls, poll/select, system information)
    ./libc-procfs x         -> ten result lines, then "ok" (/proc)
    grep -i "renguin\|personalit" /var/log/syslog

Run from a writable directory: fileio and libc create and remove temp files.
A test that hangs is stopped after 60 seconds and reported as timed out.
See docs/TESTING.md in the repository for the full guide.
