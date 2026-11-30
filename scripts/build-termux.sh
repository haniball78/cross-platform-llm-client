#!/usr/bin/env bash
# Compile termux_pty.c into libtermux.so for aarch64 Android.
#
# This must run on every build (CI and local). The old branch shipped a
# stale prebuilt libtermux.so that exported only GuestPty_* and had NO
# GuestSpawn_* symbols, so the agent's Retry path died with
# UnsatisfiedLinkError. Compiling from source here keeps the .so in sync
# with termux_pty.c and the symbol check below makes a stale .so
# impossible to ship unnoticed.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$REPO_ROOT/android/app/src/main/cpp/termux_pty.c"
OUT_DIR="$REPO_ROOT/android/app/src/main/jniLibs/arm64-v8a"
OUT="$OUT_DIR/libtermux.so"

for tool in readelf grep; do
    command -v "$tool" >/dev/null 2>&1 || { echo "build-termux: missing tool: $tool" >&2; exit 1; }
done

# --- find NDK 28.x (same discovery as build-proot.sh) -------------------
NDK=""
for cand in "${ANDROID_NDK_HOME:-}" \
            "${ANDROID_HOME:-}/ndk/28.2.13676358" \
            "${ANDROID_SDK_ROOT:-}/ndk/28.2.13676358" \
            "$HOME/Android/ndk/28.2.13676358"; do
    if [ -n "$cand" ] && [ -d "$cand/toolchains/llvm/prebuilt/linux-x86_64/bin" ]; then
        NDK="$cand"; break
    fi
done
if [ -z "$NDK" ]; then
    for base in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "$HOME/Android"; do
        if [ -d "$base/ndk" ]; then
            NDK=$(ls -d "$base"/ndk/28.* 2>/dev/null | sort -V | tail -1)
            [ -n "$NDK" ] && break
        fi
    done
fi
[ -n "$NDK" ] || { echo "build-termux: Android NDK 28.x not found (set ANDROID_NDK_HOME)" >&2; exit 1; }
TC="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
CC="$TC/aarch64-linux-android33-clang"
NM="$TC/llvm-nm"
[ -f "$SRC" ] || { echo "build-termux: missing source $SRC" >&2; exit 1; }

mkdir -p "$OUT_DIR"
echo "build-termux: compiling $SRC with $CC"
# _GNU_SOURCE is also defined in the source; pass it here as a second
# guard so compiling the file from anywhere behaves the same.
"$CC" -shared -fPIC -O2 -D_GNU_SOURCE \
    -Wl,-z,max-page-size=16384 \
    -o "$OUT" "$SRC"

# 16 KB page-size devices (Galaxy S24 Ultra) require 0x4000 alignment.
bad=$(readelf -lW "$OUT" | awk '/LOAD/ && $NF != "0x4000" {print $0}')
if [ -n "$bad" ]; then
    echo "build-termux: $OUT is NOT 16 KB aligned:" >&2
    echo "$bad" >&2
    exit 1
fi

# The whole point of rebuilding: all eight JNI entry points must exist.
for sym in \
    GuestPty_close GuestPty_createSubprocess GuestPty_setPtyUTF8Mode \
    GuestPty_setPtyWindowSize GuestPty_waitFor \
    GuestSpawn_spawnPipes GuestSpawn_waitPid GuestSpawn_killPid; do
    if ! "$NM" -D "$OUT" | grep -qF "Java_com_orailnoor_privatelm_$sym"; then
        echo "build-termux: missing JNI symbol $sym in $OUT" >&2
        exit 1
    fi
done
echo "build-termux: OK (all 8 JNI symbols present, 16 KB aligned)"
sha256sum "$OUT"
ls -l "$OUT"
