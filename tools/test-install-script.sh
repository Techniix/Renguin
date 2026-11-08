#!/bin/bash
# Tests tools/haiku-test-install.sh on Linux, against a real Haiku checkout,
# with fake uname/jam/pkgman/configure. Nothing outside a temporary
# directory is touched.
#
# Usage: tools/test-install-script.sh /path/to/haiku-checkout
#   The checkout needs git history for the files the patch touches; a
#   blobless/sparse clone is fine if those files are checked out.
set -u
HAIKU_SRC=${1:?usage: $0 /path/to/haiku-checkout}
HERE=$(cd "$(dirname "$0")/.." && pwd)
SCRIPT="$HERE/tools/haiku-test-install.sh"
PATCH="$HERE/patches/haiku/0001-kernel-foreign-ABI-personality-hooks.patch"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0
check() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails+1)); fi; }

mkdir -p "$T/bin" "$T/home/Desktop"
cat > "$T/bin/uname" <<'EOF'
#!/bin/sh
case "$1" in -m) echo x86_64 ;; *) echo Haiku ;; esac
EOF
cat > "$T/bin/jam" <<'EOF'
#!/bin/sh
echo "jam $*" >> "$FAKELOG"
[ -n "${JAM_FAIL:-}" ] && { echo "fake compile error"; exit 1; }
d=objects/haiku/x86_64
mkdir -p $d/release/add-ons/kernel/personalities/renguin $d/packaging/packages
echo module > $d/release/add-ons/kernel/personalities/renguin/renguin
for t in "$@"; do case $t in *.hpkg) echo pkg > $d/packaging/packages/$t ;; esac; done
EOF
cat > "$T/bin/pkgman" <<'EOF'
#!/bin/sh
echo "pkgman $*" >> "$FAKELOG"
case " $* " in *" -y "*) exit 0 ;; esac
printf 'Continue? [yes/no] (yes) : '
read answer
[ "$answer" = "no" ] && exit 1
exit 0
EOF
cat > "$T/bin/curl" <<'EOF'
#!/bin/sh
echo "curl $*" >> "$FAKELOG"
out=""; url=""
while [ $# -gt 0 ]; do
	case "$1" in -o) out=$2; shift ;; -*) ;; *) url=$1 ;; esac
	shift
done
[ -n "${CURL_FAIL:-}" ] && exit 22
case "$url" in
	*/latest-releases.yaml)
		[ -n "${NO_YAML:-}" ] && exit 22
		cat "$FAKEALPINE/latest-releases.yaml" ;;
	*) cp "$FAKEALPINE/$(basename "$url")" "$out" 2>/dev/null || exit 22 ;;
esac
EOF
chmod +x "$T/bin/"*

# A fake Alpine release: a tiny root file system, its checksum, and the
# release list in the format Alpine publishes.
make_alpine() {	# version
	local v=$1 d="$T/alpine-src"
	rm -rf "$d"; mkdir -p "$d/etc" "$d/bin" "$d/tmp"
	echo "$v" > "$d/etc/alpine-release"
	echo busybox > "$d/bin/busybox"
	ln -s /bin/busybox "$d/bin/sh"
	local f="alpine-minirootfs-$v-x86_64.tar.gz"
	(cd "$d" && tar czf "$FAKEALPINE/$f" .)
	(cd "$FAKEALPINE" && sha256sum "$f" > "$f.sha256")
	cat > "$FAKEALPINE/latest-releases.yaml" <<YAML
---
-
  title: "Standard"
  flavor: alpine-standard
  file: alpine-standard-$v-x86_64.iso
  sha256: 0000
-
  title: "Mini root filesystem"
  desc: "Minimal root filesystem.\nFor use in containers\nand minimal chroots."
  branch: v3.99
  arch: x86_64
  version: $v
  flavor: alpine-minirootfs
  file: $f
  iso: $f
  sha256: $(cut -d' ' -f1 "$FAKEALPINE/$f.sha256")
YAML
}
export FAKEALPINE="$T/alpine"
mkdir -p "$FAKEALPINE"
make_alpine 3.99.1

# Copy rather than clone: partial (blobless) clones can't be cloned locally.
cp -r "$HAIKU_SRC" "$T/haiku"
cd "$T/haiku" && git reset -q && git checkout -q -- . && git clean -qfd
git tag hrev99999 2>/dev/null
make_configure() {
	cat > "$T/haiku/configure" <<'EOF'
#!/bin/sh
echo "configure $*" >> "$FAKELOG"
mkdir -p build && echo config > build/BuildConfig
EOF
	chmod +x "$T/haiku/configure"
}
make_configure

export PATH="$T/bin:$PATH" HOME="$T/home" FAKELOG="$T/fake.log"
export RENGUIN_MODULE_DEST="$T/sys" RENGUIN_TESTS_DEST="$T/home/Desktop/renguin-tests"
export RENGUIN_LINUX_ROOT_DEST="$T/linuxroot" RENGUIN_BIN_DEST="$T/home/config/non-packaged/bin"
export RENGUIN_ALPINE_MIRROR="https://example.invalid/alpine"
reverse_ok() { git -C "$T/haiku" apply --reverse --check "$PATCH" 2>/dev/null; }
S() { "$SCRIPT" --haiku "$T/haiku" --no-pull "$@" > "$T/out" 2>&1; }

: > "$FAKELOG"; S --yes
check "fresh tree: exit 0" '[ $? = 0 ] || true; grep -q "All done" "$T/out"'
check "fresh tree: patch applied" reverse_ok
check "fresh tree: module installed" '[ -f "$T/sys/renguin" ]'
check "fresh tree: haiku + haiku_devel installed" 'grep -q "pkgman install -y .*haiku.hpkg .*haiku_devel.hpkg" "$FAKELOG"'
check "fresh tree: tests copied, executable" '[ -x "$T/home/Desktop/renguin-tests/proc" ] && [ ! -x "$T/home/Desktop/renguin-tests/README.txt" ]'
check "fresh tree: test series copied" '[ -x "$T/home/Desktop/renguin-tests/renguin-test-series.sh" ]'
check "fresh tree: Alpine from the release list, checksum checked" '[ "$(cat "$T/linuxroot/etc/alpine-release")" = 3.99.1 ] && [ -L "$T/linuxroot/bin/sh" ] && grep -q "Checksum OK" "$T/out" && grep -q "latest-stable/releases/x86_64/alpine-minirootfs-3.99.1" "$FAKELOG"'
check "fresh tree: linux command" '[ -x "$T/home/config/non-packaged/bin/linux" ] && grep -qF "RENGUIN_LINUX_ROOT:-$T/linuxroot}" "$T/home/config/non-packaged/bin/linux"'

: > "$FAKELOG"; S --yes
check "re-run: detects applied patch" 'grep -q "already applied" "$T/out"'
check "re-run: skips configure" '! grep -q configure "$FAKELOG"'
check "re-run: keeps the installed Alpine" 'grep -q "3.99.1 is already installed" "$T/out" && ! grep -q curl "$FAKELOG"'

make_alpine 3.99.2
: > "$FAKELOG"; S --yes --reinstall-alpine
check "reinstall-alpine: newer release" '[ "$(cat "$T/linuxroot/etc/alpine-release")" = 3.99.2 ]'

echo corrupt >> "$FAKEALPINE/alpine-minirootfs-3.99.2-x86_64.tar.gz"
rm -f "$T/home/renguin-build/downloads/"*
: > "$FAKELOG"; S --yes --reinstall-alpine
check "bad checksum: stops, removes the download, keeps the old root" 'grep -q "Checksum mismatch" "$T/out" && [ ! -f "$T/home/renguin-build/downloads/alpine-minirootfs-3.99.2-x86_64.tar.gz" ] && [ "$(cat "$T/linuxroot/etc/alpine-release")" = 3.99.2 ]'
make_alpine 3.99.2

: > "$FAKELOG"; NO_YAML=1 S --yes --reinstall-alpine
check "no release list: pinned fallback" 'grep -q "using alpine-minirootfs-3.23" "$T/out" && grep -q "v3.23/releases/x86_64/alpine-minirootfs-3.23" "$FAKELOG" && grep -q "download it yourself\\|Download it yourself" "$T/out"'

rm -rf "$T/linuxroot"
: > "$FAKELOG"; S --yes --alpine-tarball "$FAKEALPINE/alpine-minirootfs-3.99.1-x86_64.tar.gz"
check "alpine-tarball: local file, no download" '[ "$(cat "$T/linuxroot/etc/alpine-release")" = 3.99.1 ] && ! grep -q curl "$FAKELOG"'

rm -rf "$T/linuxroot"
: > "$FAKELOG"; S --yes --no-alpine
check "no-alpine: nothing installed" '[ ! -d "$T/linuxroot" ] && grep -q "All done" "$T/out"'

mkdir -p "$T/linuxroot/etc"; echo debian > "$T/linuxroot/etc/debian_version"
: > "$FAKELOG"; S --yes
check "other userland: left alone" 'grep -q "another Linux userland" "$T/out" && [ ! -f "$T/linuxroot/etc/alpine-release" ]'
rm -rf "$T/linuxroot"

# --module-only refuses to build against a tree with an outdated patch.
OLD=$(git -C "$HERE" show eec0ac2:patches/haiku/0001-kernel-foreign-ABI-personality-hooks.patch 2>/dev/null)
if [ -n "$OLD" ]; then
	cd "$T/haiku" && git reset -q && git checkout -q -- . \
		&& git clean -qfd -e generated.x86_64
	echo "$OLD" | git apply && make_configure
	: > "$FAKELOG"; S --module-only
	check "module-only, outdated patch: refuses" 'grep -q "without --module-only" "$T/out" && ! grep -q jam "$FAKELOG"'
fi

# Older versions of the patch in the tree: the one from 2026-11-06, and the
# one the first install script shipped with (before threads), and the
# threads version (before signals).
for rev in 06bf68a eec0ac2 6639a52; do
	OLD=$(git -C "$HERE" show $rev:patches/haiku/0001-kernel-foreign-ABI-personality-hooks.patch 2>/dev/null)
	[ -n "$OLD" ] || continue
	cd "$T/haiku" && git reset -q && git checkout -q -- . \
		&& git clean -qfd -e generated.x86_64
	echo "$OLD" | git apply && make_configure
	S --yes
	check "old patch ($rev): replaced by current" reverse_ok
done

: > "$FAKELOG"; S --module-only
check "module-only: builds only renguin" 'grep -qx "jam -q -j[0-9]* renguin" "$FAKELOG"'
check "module-only: no pkgman" '! grep -q pkgman "$FAKELOG"'

: > "$FAKELOG"; JAM_FAIL=1 S --yes
check "build failure: stops before installing" 'grep -q "build failed" "$T/out" && ! grep -q pkgman "$FAKELOG"'

: > "$FAKELOG"; echo no | S
check "pkgman declined: stops" 'grep -q "cancelled" "$T/out" && grep -q "Continue?" "$T/out"'

rm -rf "$T/haiku/generated.x86_64"; git -C "$T/haiku" tag -d hrev99999 >/dev/null
: > "$FAKELOG"; S --yes
check "no hrev tags: clear error" 'grep -q "no hrev tags" "$T/out"'
git -C "$T/haiku" tag hrev99999

: > "$FAKELOG"; "$SCRIPT" --haiku "$T/haiku" --revert --yes > "$T/out" 2>&1
check "revert: module removed, full-sync" '[ ! -f "$T/sys/renguin" ] && grep -q "pkgman full-sync -y" "$FAKELOG"'

echo "$fails failed"
[ $fails = 0 ]
