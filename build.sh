#!/bin/sh
# Build the patched selinux_hook KPM.
#
#   ./build.sh            -> normal build (silent logs, version 1.1.7)
#   ./build.sh debug      -> debug build (verbose logs, version 1.1.7-debug)
#
# Requirements: git, patch, make, and one of
#   * TOOLCHAIN=/path/to/arm-gnu-toolchain-12.2.rel1-x86_64-aarch64-none-elf
#   * apt's gcc-aarch64-linux-gnu
#   * ANDROID_NDK_HOME / ANDROID_NDK (the Makefile picks the NDK up by itself)
set -eu

MODE="${1:-normal}"
WORK="${WORK:-$PWD/work}"
UPSTREAM="https://github.com/Admirepowered/selinux_hook.git"
TOOLCHAIN="${TOOLCHAIN:-}"
HERE="$PWD"

mkdir -p "$WORK"

if [ ! -d "$WORK/selinux_hook" ]; then
    git clone --recursive "$UPSTREAM" "$WORK/selinux_hook"
fi

cd "$WORK/selinux_hook"

# Apply the patch set if not already applied
if ! grep -q 'SELINUX_HOOK_VERBOSE' selinux_hook/selinux_hook.c; then
    patch -p1 < "$HERE/selinux_hook.patch"
fi

# Our Makefile adds the VERBOSE=1 switch
cp "$HERE/selinux_hook/Makefile" selinux_hook/Makefile

BUILD_ARGS=""
if [ -n "$TOOLCHAIN" ]; then
    BUILD_ARGS="TARGET_COMPILE=$TOOLCHAIN/bin/aarch64-none-elf-"
elif command -v aarch64-linux-gnu-gcc >/dev/null 2>&1; then
    BUILD_ARGS="TARGET_COMPILE=aarch64-linux-gnu-"
elif [ -n "${ANDROID_NDK_HOME:-}" ] || [ -n "${ANDROID_NDK:-}" ]; then
    : # Makefile resolves the NDK clang wrapper
else
    echo "No compiler found." >&2
    echo "Set TOOLCHAIN=/path/to/arm-gnu-toolchain-... , or install gcc-aarch64-linux-gnu," >&2
    echo "or export ANDROID_NDK_HOME." >&2
    exit 1
fi

if [ "$MODE" = "debug" ]; then
    # shellcheck disable=SC2086
    make -C selinux_hook $BUILD_ARGS VERBOSE=1 SELINUX_VERSION=1.1.7-debug
else
    # shellcheck disable=SC2086
    make -C selinux_hook $BUILD_ARGS
fi

echo
echo "built:"
ls -l selinux_hook/*.kpm
