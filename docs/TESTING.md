# Building and testing Renguin

Renguin has not yet run on a booted Haiku system. Every file is checked
against Haiku's real headers (section 0), and the test programs pass on real
Linux, but the first boot is where real bugs will show up. These are the steps
to get there. Please report what happens (section 8).

## Quickest: install on your own Haiku machine with the script

On an x86-64 Haiku machine with a Haiku source checkout, one script does
everything: it updates Renguin, applies (or refreshes) the kernel patch,
builds the patched `haiku` and `haiku_devel` packages and the module,
installs them, copies the test programs and the test series to your
Desktop, downloads and installs an Alpine Linux userland (the Linux root,
checksum-verified), and installs a `linux` command that opens a Linux
shell.

```sh
mkdir -p ~/renguin-build && cd ~/renguin-build
git clone -b stage5-libc-dynamic https://github.com/Techniix/Renguin.git renguin
git clone https://review.haiku-os.org/haiku.git haiku     # skip if you have it
~/renguin-build/renguin/tools/haiku-test-install.sh
```

Then reboot and run the test series:

```sh
~/Desktop/renguin-tests/renguin-test-series.sh
```

It checks things in order, from the most basic up, and stops at the first
level with a failure so you know where to look:

| Level | Checks |
| --- | --- |
| 1. Setup | Haiku x86-64, the module is installed, the smallest Linux program (`hello`) runs, the kernel loaded the module |
| 2. Test suite | the 18 prebuilt test programs (`run-tests.sh`) |
| 3. Linux userland | Alpine's busybox starts, `uname` says Linux, files come from the Linux root, the shell runs |
| 4. Everyday commands | `ls`, `cat`, `cp`, `mv`, `ln`, `chmod`, `touch -d`, `find`, `grep`, `sed`, `awk`, `sort`, `tar`, `gzip`, `dd`, `du`, `df`, `date`, `id`, ... |
| 5. Shell and `/proc` | pipelines, scripts, traps, killing children, `ps`, `top`, `free`, `uptime`, `mount`, `pgrep`, `timeout`, `stat -f` |

Everything (with the Renguin lines from the system log) is saved to
`~/renguin-test-results.txt`: that file is the thing to send. Options:
`--level N` stops after level N; `--keep-going` runs every level even after
a failure.

After that, try the interactive side yourself (section 6):

```sh
linux                 # a Linux shell; "exit" returns to Haiku
linux uname -a        # or one command
```

**Updating later:** run the same command again. It pulls the latest Renguin,
refreshes the kernel patch if it changed, rebuilds only what changed, and
reinstalls. When the kernel patch changes (it did for threads and again for
signals, both 2026-11-07), the first run afterwards rebuilds and reinstalls
the packages too; reboot afterwards.

Useful options:

| Option | Use |
| --- | --- |
| `--haiku DIR` | your Haiku checkout, if it isn't `~/renguin-build/haiku` |
| `--module-only` | after a module-only change: rebuild and install just the module, no packages. Refuses (and says so) when the kernel patch has changed since the tree was last patched, because a newer module would not load on the older kernel |
| `--yes` | don't ask before installing packages |
| `--dry-run` | show what it would do |
| `--no-alpine` | don't install the Alpine userland |
| `--alpine-tarball FILE` | install Alpine from a downloaded `alpine-minirootfs-*-x86_64.tar.gz` instead of fetching it |
| `--reinstall-alpine` | replace the installed Alpine (for example with a newer release) |
| `--revert` | remove the module and go back to the repository's system packages |

Before changing anything, `pkgman` shows what it will install and asks.
It should only replace `haiku` and `haiku_devel`. `haiku_devel` is pinned to
the exact `haiku` version, so both are rebuilt together and your development
setup keeps working. If it wants to remove anything else, answer no and
send the log (`~/renguin-install.log`).

If the machine doesn't boot afterwards: hold **Shift** (or press Space) at
boot, choose **Select boot volume**, your disk, **Select state**, and pick the
state from before the install. Haiku keeps it automatically.

`tools/test-install-script.sh` tests the script itself on Linux, with fake
Haiku tools.

The rest of this guide is the manual route, building a separate VM image.

**If you already applied an older version of the patch** to your Haiku
checkout, put the checkout back first and apply the current one (your
`UserBuildConfig` is not touched by this):

```sh
cd /path/to/haiku
git checkout -- headers src
rm -f headers/private/kernel/foreign_personality.h \
      src/system/kernel/foreign_personality.cpp
rm -rf src/add-ons/kernel/personalities
git apply /path/to/renguin/patches/haiku/0001-kernel-foreign-ABI-personality-hooks.patch
cp -r /path/to/renguin/haiku/src/add-ons/kernel/personalities src/add-ons/kernel/
```

Then rebuild: jam only recompiles what changed.

**Short version:** apply the patch to a Haiku checkout, add one line to
`UserBuildConfig`, build `haiku.vmdk`, boot it in VirtualBox, run
`./run-tests.sh` in the test folder on the Desktop, and send back the output
and `grep renguin /var/log/syslog`.

---

## What you need

- A machine that can build Haiku x86-64. Either:
  - **Linux** (or WSL2 on Windows, inside the Linux filesystem, which is
    case-sensitive): the official cross build from Haiku's
    [`ReadMe.Compiling.md`](https://github.com/haiku/haiku/blob/master/ReadMe.Compiling.md),
    or
  - **Haiku itself** (x86-64): it ships the needed compilers.
- **VirtualBox** (or QEMU) to boot the result. Use a VM for the first kernel
  test, not your main install: a kernel patch can fail to boot.
- About 30 GB of disk space and an hour or two for the first full build.
  Later builds are incremental.

The patch was checked against Haiku `master` at
`fd8aec24d515c1a6d4873983bb8b7fa2ac592a47` (2026-11-06). It was written
against `dd55696f` (`patches/haiku/BASE_COMMIT`) and applies to both.

---

## 0. Pre-flight check (2 minutes, any Linux machine)

Before spending an hour on a build, make sure the module still compiles
against *your* Haiku checkout. This uses the host `g++` in Haiku kernel mode,
so it catches wrong API names, signatures and header changes. After you apply
the patch (step 1) it also checks the patched kernel files and assembles the
syscall-entry assembly.

```sh
/path/to/renguin/tools/check-module.sh /path/to/haiku
```

Every line should say `ok`. Also:

```sh
python3 /path/to/renguin/tools/check-syscall-numbers.py   # 0 mismatches
```

---

## 1. Patch Haiku and add the module

```sh
git clone https://github.com/haiku/haiku.git
git clone https://github.com/haiku/buildtools.git   # Linux builds only
cd haiku

# The kernel ABI-personality hooks (small, ABI-neutral).
git apply /path/to/renguin/patches/haiku/0001-kernel-foreign-ABI-personality-hooks.patch

# The Renguin module source.
cp -r /path/to/renguin/haiku/src/add-ons/kernel/personalities src/add-ons/kernel/
```

Now tell the image build to include the module, and the test programs. Create
`build/jam/UserBuildConfig` (or add to it):

```jam
# Renguin: install the module as a non-packaged kernel add-on, so later
# module-only updates are a file copy (section 7) instead of a rebuild.
AddFilesToHaikuImage system non-packaged add-ons kernel personalities
	: renguin ;

# Renguin test programs, copied to ~/Desktop/renguin-tests. Build or unpack
# them first (section 3). Arguments: target dir : source dir : new name.
CopyDirectoryToHaikuImage home Desktop
	: /path/to/renguin/tests/linux/prebuilt/renguin-tests : renguin-tests ;
```

(Rule signatures from `build/jam/ImageRules`:
`AddFilesToHaikuImage <dir tokens> : <targets>` and
`CopyDirectoryToHaikuImage <dir tokens> : <source dir> : <target name>`.)

Why this matters: building a kernel add-on does not put it into the image.
Haiku's image lists its kernel add-ons explicitly (`build/jam/packages/Haiku`).
Without the `AddFilesToHaikuImage` line, the image boots without Renguin.

---

## 2. Build a bootable image

**On Linux** (from `ReadMe.Compiling.md`):

```sh
mkdir generated.x86_64 && cd generated.x86_64
../configure --cross-tools-source ../../buildtools --build-cross-tools x86_64
jam -q -j$(nproc) @nightly-vmware        # produces haiku.vmdk
```

**On Haiku** (x86-64), configure for the native compilers instead. This
follows the ReadMe's pattern for Haiku hosts; check `../configure --help` if
your version differs:

```sh
mkdir generated.x86_64 && cd generated.x86_64
../configure --target-arch x86_64
jam -q -j4 @nightly-vmware
```

The build downloads packages from Haiku's servers, so it needs network
access. Use `@nightly-anyboot` instead for an ISO/USB image for real
hardware.

Before the full build, you can build just the kernel and the module quickly,
to see compile errors early:

```sh
jam -q kernel_x86_64 renguin
```

---

## 3. Get the Linux test programs

**Prebuilt:** `tests/linux/prebuilt/renguin-tests/` in this repository has
every program already built and branded, plus `run-tests.sh`. Point
`CopyDirectoryToHaikuImage` at that folder; no Linux toolchain needed.

**Or build them** on any Linux x86-64 machine with gcc and glibc's static
library (`libc6-dev` on Debian/Ubuntu):

```sh
cd /path/to/renguin/tests/linux/poc
make                 # builds and brands everything
./run-tests.sh .     # on Linux: 18 passed, 0 failed
```

| Program | What it exercises | Needs |
| --- | --- | --- |
| `hello` | `write`, `exit_group` | brand |
| `exit` | `exit` (single thread) | brand |
| `ebadf` | errno translation (`EBADF` = 9) | brand |
| `enosys` | unknown syscall → `ENOSYS` (38) | brand |
| `xmm` | vector registers survive a syscall | brand |
| `args` | argv/envp/auxv stack layout | brand |
| `mem` | `mmap`/`munmap`/`brk`/`uname` | brand |
| `fileio` | open/read/write/seek/stat, `fcntl`, `dup3`, `pipe2`, `getdents64`, `getcwd`, mkdir/unlink, `/proc/self/exe` | brand |
| `ids` | pids/tids, `prlimit64`, clocks, `nanosleep`, `getrandom`, `umask`, EFAULT on kernel pointers | brand |
| `proc` | `fork`, glibc-style `clone`, `vfork`, `execve` (also of a `#!` script), `wait4` statuses, exec errors, a child killed by `SIGTERM` | brand |
| `libc` | **real static glibc**: printf, malloc, stdio files, exit status | nothing (glibc marks it Linux) |
| `libc-pie` | the same as a **static PIE** (ET_DYN, random load address) | nothing |
| `threads` | raw threads: `clone(CLONE_THREAD)` with `SETTLS`/`PARENT_SETTID`/`CHILD_CLEARTID`, `clone3`, `futex` wait/wake/bitset/timeouts/`CMP_REQUEUE`/`WAKE_OP`, robust lists, `set_tid_address`, inherited FPU rounding mode, `sched_getaffinity`, `getcpu` | brand |
| `signals` | raw signals: `rt_sigaction` with a restorer, the Linux signal frame (arguments, siginfo, ucontext), `rt_sigreturn` restoring registers, XMM and MXCSR, masks and pending signals, `SA_NODEFER`/`SA_RESETHAND`, nesting, a `SIGSEGV` handler that edits the context, `sigaltstack`, syscall restart with and without `SA_RESTART` (wait4, a pipe read, nanosleep), `rt_sigsuspend`, `rt_sigtimedwait`, `rt_sigqueueinfo`, interval timers, a signal for one thread, faults that end the process even with the signal blocked or ignored, unhandled real-time signals, a handler's initial FPU state, AVX state across a handler | brand |
| `libc-signals` | **glibc signals**: `signal`/`raise`, `sigqueue`, `siglongjmp` out of a `SIGSEGV` handler, `setitimer` + `pause`, `sigwait`, `pthread_kill`, `pthread_cancel`, `SA_ONSTACK` | nothing |
| `pthread` | **glibc threads**: create/join, thread-local variables, mutexes, condition variables (also timed), `pthread_once`, semaphores, barriers, detached threads, robust mutexes | nothing |

"brand" means the program has no Linux marker of its own, so `make` stamps
`EI_OSABI = Linux` into it with `tools/renguin-brand`, like FreeBSD's
`brandelf`. glibc programs carry a GNU ABI note and the GNU OS/ABI byte, which
Renguin recognizes on its own.

---

## 4. Boot it in VirtualBox

1. New VM → type **Other**, version **Other/Unknown (64-bit)**, 2 GB+ RAM,
   EFI **off**.
2. Storage → add `generated.x86_64/haiku.vmdk` as a SATA hard disk.
3. Optional but very useful: Settings → Serial Ports → enable Port 1, mode
   **Raw File**, path e.g. `renguin-serial.log`. Haiku writes kernel debug
   output there, which survives crashes.
4. Boot. If it reaches the desktop, the kernel patch does not break native
   Haiku: that is the first result worth reporting.

If it drops into the kernel debugger (KDL), type `bt` and photograph or copy
the screen; that backtrace is exactly what is needed.

---

## 5. Run the tests

Open Terminal:

```sh
cd ~/Desktop/renguin-tests
./hello ; echo $?            # expect: hello   then   42
./run-tests.sh .             # expect: 18 passed, 0 failed
./libc hi                    # expect: hello from libc, argc=2 hi  (exit 3)
./threads                    # expect: ok
./pthread                    # expect: eight result lines, then ok
./signals                    # expect: ok
./libc-signals               # expect: eight result lines, then ok
grep -i "renguin\|personalit" /var/log/syslog
```

In the syslog you should see the personality load
(`foreign personality: loaded personalities/renguin/v1 (linux)` and
`renguin: Linux x86-64 personality loaded`). For any missing syscall you
see one line per program, such as
`renguin: team 1234: unimplemented Linux syscall 7 (poll)`.

Also check that native Haiku still behaves: open a few apps, run `ls`,
`pkgman search x`, build something small. Native programs never take Renguin's
paths. If they misbehave, that is a patch bug and high priority.

---

## 6. Dynamic programs: a Linux userland (optional, the exciting part)

Renguin can now load dynamically linked programs: it maps the program and its
ELF interpreter (`ld-musl` or `ld-linux`), and looks absolute paths up in a
Linux root first, like FreeBSD's `/compat/linux`. The root is
`/boot/system/non-packaged/compat/linux`.

`haiku-test-install.sh` installs Alpine for you (unless `--no-alpine`) and
adds the `linux` command, so with the script you can skip to the commands
below. To do it by hand: the easiest userland is **Alpine's minirootfs**
(about 3 MB, musl). Download `alpine-minirootfs-<version>-x86_64.tar.gz` from
<https://alpinelinux.org/downloads/> (section "Mini root filesystem") in
WebPositive, then:

```sh
mkdir -p /boot/system/non-packaged/compat/linux
cd /boot/system/non-packaged/compat/linux
tar xzf ~/Downloads/alpine-minirootfs-*-x86_64.tar.gz
```

No reboot needed; Renguin checks for the root each time a program starts.
Alpine's `/bin/busybox` is a dynamically linked musl PIE, so these test the
interpreter loading, `mmap` of shared objects, and path translation:

```sh
L=/boot/system/non-packaged/compat/linux
$L/bin/busybox echo hello from Alpine
$L/bin/busybox uname -a                 # Linux haiku 6.1.0-renguin ...
$L/bin/busybox cat /etc/alpine-release  # read from inside the Linux root
$L/bin/busybox ls -l /etc               # getdents64 + stat; /etc is Alpine's
$L/bin/busybox sha256sum /etc/passwd
$L/bin/busybox pwd
```

Process creation works now, so the shell is worth trying too:

```sh
$L/bin/busybox sh -c 'echo hi from ash; ls /etc | wc -l; uname -m'
$L/bin/busybox env | head -3
```

Signal handlers run now, so an interactive shell's Ctrl-C handling should
work; job control (Ctrl-Z, `fg`) depends on terminal process-group support
that hasn't been tested yet. Differences from Linux in signals: Linux
real-time signals 42-64 (and `SIGSTKFLT`, `SIGPWR`) can be blocked but not
delivered, as Haiku has only 8 real-time signals (they carry Linux 34-41).
A Linux program that crashes ends with `SIGSEGV` (or `SIGILL`, `SIGFPE`,
...) the Linux way, without Haiku's crash dialog.
Threads work, with these differences from Linux: only the main thread can
`execve` (Haiku's rule; others get `EPERM`), a main thread that calls
`pthread_exit()` ends the whole process, and futexes are private to a
process (two processes sharing memory can't wait on each other's futexes).
`ls /` shows the Linux root's `/`, as on FreeBSD; Haiku paths that don't exist
in the Linux root (such as `/boot/home`) still resolve to Haiku's own.
`/dev` always comes from Haiku.

A glibc userland (Debian or Ubuntu, for example from `debootstrap` on Linux)
works the same way: put it in the same directory and run its programs.

### Interactive checks (the `linux` command)

The test series covers commands that print something checkable. These need
a person at the keyboard; try them in `linux`, and note which work:

- Line editing: arrow keys, history (up arrow), Tab completion of file names.
- Ctrl-C stops `sleep 100`; Ctrl-Z suspends it, `jobs` lists it, `fg` brings
  it back.
- `vi /tmp/x` (busybox vi): typing, `:wq`. `less /etc/passwd`, `q` to quit.
- `top` refreshes every few seconds; `q` quits. Resizing the Terminal window
  while it runs.
- `cat /proc/cpuinfo`, `ps`, `free`, `df -h`, `mount`, `ls /proc`,
  `ls -l /proc/self/fd`.
- `ls /boot/home` (a Haiku path, seen from Linux).

### What `/proc` does and doesn't do yet

Renguin generates `/proc` itself (like FreeBSD's linprocfs, but without a
mount): the process directories (`stat`, `status`, `statm`, `cmdline`,
`environ`, `comm`, `maps`, `mounts`, `mountinfo`, `cgroup`, `exe`, `cwd`,
`root`, `fd/`, `task/`), `self` and `thread-self`, the system files
(`cpuinfo`, `meminfo`, `stat`, `uptime`, `loadavg`, `version`,
`filesystems`, `mounts`, `swaps`) and a few `/proc/sys` values. Links into
`/proc` from the Linux root (Alpine's `/etc/mtab`) work. Known gaps:

- `cd /proc` fails ("Permission denied"); use full paths (`ls /proc/self`).
- Paths that go *through* a `/proc` link (`/proc/self/root/etc/passwd`,
  `/proc/self/cwd/file`) are not found.
- No `/proc/net`, `/proc/<pid>/io`, `/proc/<pid>/limits`, `/proc/sys/net`.
- Other processes' `cmdline` is Haiku's copy of the arguments (spaces
  between them, at most 64 characters); a process's own is exact.
- Each open of a `/proc` file writes it to a temporary file in
  `/boot/system/cache/tmp` and deletes it right away.

Other known differences: BFS has no hard links (`ln` without `-s` fails with
"Operation not permitted", as on Linux file systems without them), `epoll`, `eventfd` and sockets are not there
yet (programs that need them, such as `wget` or `ping`, log "unimplemented
Linux syscall" lines), and extended attributes report "not supported".

---

## 7. Iterating: updating only the module

The module lives in `/boot/system/non-packaged/add-ons/kernel/personalities/`,
not inside the read-only system package. So after a module-only change:

```sh
# on the build machine
jam -q renguin
# the result:
#   generated.x86_64/objects/haiku/x86_64/release/add-ons/kernel/personalities/renguin/renguin
```

Copy that file over
`/boot/system/non-packaged/add-ons/kernel/personalities/renguin` in the VM
and reboot. Changes to the kernel patch itself still need a new image.

If you boot with **"Disable user add-ons"** in the boot menu's safe mode
options, non-packaged add-ons are not loaded and Linux programs fall back
to "not an executable". That is a handy way to boot past a broken module.

---

## 8. What to report

- Did the patched image boot to the desktop? Do native apps work?
- Output of `./run-tests.sh .`
- `grep -i "renguin\|personalit" /var/log/syslog`
- For a crash or KDL: the backtrace (`bt`) and the last lines of the serial
  log.
- `~/renguin-test-results.txt` from `renguin-test-series.sh`.
- If you tried Alpine: which busybox commands worked and which did not, with
  their syslog lines.
- If `threads` or `pthread` fails or times out: its output (it names the
  first check that failed) and the syslog lines from that run.

---

## Troubleshooting

| Symptom | Likely cause |
| --- | --- |
| Linux program: "not an executable" / runtime_loader error | Module not loaded. Check the syslog for `foreign personality: loaded`; check that the file is in `/boot/system/non-packaged/add-ons/kernel/personalities/`; make sure safe mode "Disable user add-ons" is off. |
| A static musl program is not recognized | It has no Linux marker. Run `renguin-brand` on it. |
| `... needs the Linux interpreter ..., which is missing` in syslog | Dynamic program without a Linux root in place (section 6). |
| `git apply` fails | Haiku moved on. The hunks are small; apply them by hand and tell us which one moved. |
| `check-module.sh` fails | A Haiku API the module uses changed. Send the output. |
| Linux programs stopped working after an update; syslog mentions an unresolved symbol in `renguin` | The module is newer than the installed kernel (the kernel patch changed). Run the install script without `--module-only`, then reboot. |
| `threads` or `pthread` reported as timed out | A thread never woke up. Send its output and the syslog; `run-tests.sh` stops any test after 60 seconds. |
| `signals` or `libc-signals` fails | The output names the first check that failed; send it with the syslog lines from that run. A crash there (KDL) points at the signal frame code: send the backtrace. |

## What was verified, and how

- `tools/check-module.sh` compiles every module source, plus the patched
  `team.cpp`, `thread.cpp`, `arch_thread.cpp` and `foreign_personality.cpp`,
  against Haiku `master` headers in kernel mode (`-Wall -Wextra`, no
  warnings). It also generates `asm_offsets.h` the way Haiku's build does and
  assembles the patched `interrupts.S`.
- `tools/check-syscall-numbers.py` checks all 110 dispatched syscall numbers
  against FreeBSD's `syscalls.master`.
- All 18 test programs are built and pass on real Linux, establishing the
  expected results (the thread tests 300 and 100 runs in a row);
  `strace` confirms every syscall they make is implemented.
- `tools/futex-host-test/run.sh` runs the futex implementation itself
  (`futex.cpp`) as a Linux program against stand-ins for the Haiku kernel
  APIs and races it from many threads, plain and under ThreadSanitizer and
  AddressSanitizer: wakeups, bitsets, requeues (including a requeued waiter
  timing out), `WAKE_OP`, timeouts against wakeups.
- `tools/test-install-script.sh` runs the install script against a real
  Haiku checkout with fake Haiku tools (17 checks, including upgrading from
  each earlier patch).
- **Not yet verified:** a full jam build with Haiku's cross-compiler, linking
  the module against `kernel.so`, and running on Haiku. That is this guide.
