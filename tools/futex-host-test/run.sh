#!/bin/sh
# Builds and runs the futex host test three ways: plain, with
# ThreadSanitizer, and with AddressSanitizer.
# Usage: tools/futex-host-test/run.sh [c++ compiler]
set -e
CXX=${1:-g++}
HERE=$(cd "$(dirname "$0")" && pwd)
MODULE="$HERE/../../haiku/src/add-ons/kernel/personalities/renguin"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# futex.cpp includes "renguin.h" from its own directory; build a copy next
# to the stand-in instead.
cp "$MODULE/futex.cpp" "$MODULE/linux_defs.h" "$TMP/"
cp "$HERE/shim/renguin.h" "$TMP/"

for mode in plain thread address; do
	flags="-O1 -g"
	[ "$mode" = plain ] || flags="$flags -fsanitize=$mode"
	"$CXX" -std=c++17 -Wall -Wno-unused-function $flags -I"$TMP" -I"$HERE/shim" \
		"$TMP/futex.cpp" "$HERE/test.cpp" -o "$TMP/test-$mode" -pthread
	printf '%-8s ' "$mode"
	"$TMP/test-$mode"
done
