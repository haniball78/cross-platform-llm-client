#!/usr/bin/env bash
# Build proot (plus its loader) from source for aarch64 Android and drop
# the two binaries into the app's jniLibs dir, so the APK never relies on
# committed binaries. Used by CI (.github/workflows/build-apk.yml) and by
# local builds: run this once after a fresh clone.
#
# What it builds (all pinned, all hash-checked where an upstream hash exists):
#   talloc 2.4.2  (proot's only library dependency) — cross-compiled with
#                   the NDK and linked statically into proot.
#   proot v5.1.107.102 from termux/proot — built as a PIE executable
#                   (named libproot.so so the APK puts it in the native-lib
#                   dir, which stays executable under targetSdk 35) plus
#                   its static loader (libproot-loader.so, PROOT_LOADER).
#                   The Termux fork is required: stock proot 5.5.0 has NO
#                   src/tracee/seccomp.c, so an Android SIGSYS from the
#                   outer seccomp policy is unhandled and the guest dies
#                   silently with exit 255. Termux's fork handles SIGSYS
#                   and restarts the translated syscall.
# Both are linked with -Wl,-z,max-page-size=16384 so they run on 16 KB
# page-size devices (e.g. Galaxy S24 Ultra). Alignment is verified here
# with readelf; the build fails if any LOAD segment is not 0x4000.
#
# Requirements: curl, git, make, python3, pkg-config, readelf, and an
# Android NDK 28.x (ANDROID_NDK_HOME, or $ANDROID_HOME/ndk, or ~/Android).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="$REPO_ROOT/android/app/src/main/jniLibs/arm64-v8a"
PROOT_COMMIT="v5.1.107.102"      # termux/proot tag — has SIGSYS/seccomp handling
PROOT_VERSION="v5.1.107.102"
TALLOC_VERSION="2.4.2"
TALLOC_SHA256="85ecf9e465e20f98f9950a52e9a411e14320bc555fa257d87697b7e7a9b1d8a6"
TALLOC_URL="https://www.samba.org/ftp/talloc/talloc-${TALLOC_VERSION}.tar.gz"
ANDROID_API=33

for tool in curl git make python3 pkg-config readelf; do
    command -v "$tool" >/dev/null 2>&1 || { echo "build-proot: missing required tool: $tool" >&2; exit 1; }
done

# --- find NDK 28.x -------------------------------------------------------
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
[ -n "$NDK" ] || { echo "build-proot: Android NDK 28.x not found (set ANDROID_NDK_HOME)" >&2; exit 1; }
TC="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
echo "build-proot: NDK $NDK"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# --- talloc (static, cross-compiled) --------------------------------------
echo "build-proot: downloading talloc $TALLOC_VERSION"
curl -fsSL "$TALLOC_URL" -o "$WORK/talloc.tar.gz"
echo "$TALLOC_SHA256  $WORK/talloc.tar.gz" | sha256sum -c -
tar xzf "$WORK/talloc.tar.gz" -C "$WORK"
TALLOC_SRC="$WORK/talloc-$TALLOC_VERSION"
TALLOC_INSTALL="$WORK/talloc-install"
mkdir -p "$TALLOC_INSTALL/lib/pkgconfig" "$TALLOC_INSTALL/include"

# Cross-compile answers for waf's configure checks (cannot run on host).
cat > "$TALLOC_SRC/cross-answers.txt" <<'EOF'
Checking uname sysname type: "Linux"
Checking uname machine type: "dontcare"
Checking uname release type: "dontcare"
Checking uname version type: "dontcare"
Checking simple C program: OK
building library support: OK
Checking for large file support: OK
Checking for -D_FILE_OFFSET_BITS=64: OK
Checking for WORDS_BIGENDIAN: OK
Checking for C99 vsnprintf: OK
Checking for HAVE_SECURE_MKSTEMP: OK
rpath library support: OK
-Wl,--version-script support: FAIL
Checking correct behavior of strtoll: OK
Checking correct behavior of strptime: OK
Checking for HAVE_IFACE_GETIFADDRS: OK
Checking for HAVE_IFACE_IFCONF: OK
Checking for HAVE_IFACE_IFREQ: OK
Checking getconf LFS_CFLAGS: OK
Checking for large file support without additional flags: OK
Checking for working strptime: OK
Checking for HAVE_SHARED_MMAP: OK
Checking for HAVE_MREMAP: OK
Checking for HAVE_INCOHERENT_MMAP: OK
Checking getconf large file support flags work: OK
EOF

(
    cd "$TALLOC_SRC"
    export CC="$TC/aarch64-linux-android$ANDROID_API-clang"
    export AR="$TC/llvm-ar" RANLIB="$TC/llvm-ranlib" STRIP="$TC/llvm-strip"
    ./configure --prefix="$TALLOC_INSTALL" --disable-rpath --disable-python \
        --cross-compile --cross-answers=cross-answers.txt >/dev/null
    make -j"$(nproc)" >/dev/null
    cp talloc.h "$TALLOC_INSTALL/include/"
    "$TC/llvm-ar" rcu "$TALLOC_INSTALL/lib/libtalloc.a" bin/default/talloc.c.5.o
    "$TC/llvm-ranlib" "$TALLOC_INSTALL/lib/libtalloc.a"
)
cat > "$TALLOC_INSTALL/lib/pkgconfig/talloc.pc" <<EOF
prefix=$TALLOC_INSTALL
exec_prefix=\${prefix}
libdir=\${exec_prefix}/lib
includedir=\${prefix}/include
Name: talloc
Description: Hierarchical memory pool system
Version: $TALLOC_VERSION
Libs: -L\${libdir} -ltalloc
Cflags: -I\${includedir}
EOF
echo "build-proot: talloc built: $(ls -la "$TALLOC_INSTALL/lib/libtalloc.a" | awk '{print $5}') bytes"

# --- proot + loader --------------------------------------------------------
echo "build-proot: cloning proot $PROOT_COMMIT"
git clone -q https://github.com/termux/proot.git "$WORK/proot"
git -C "$WORK/proot" checkout -q "$PROOT_COMMIT"
(
    cd "$WORK/proot/src"
    export PKG_CONFIG_PATH="$TALLOC_INSTALL/lib/pkgconfig"
    # NOTE: LDFLAGS must come from the environment, not the make command
    # line — a command-line LDFLAGS replaces the Makefile's own additions
    # (including -ltalloc) instead of appending to them.
    # The Termux fork's GNUmakefile does NOT run pkg-config: it only has
    # `LDFLAGS += -ltalloc`, so the talloc include dir and library dir
    # must be supplied here. -Wno-implicit-function-declaration is needed
    # because NDK 28 clang treats C99 implicit declarations as errors in
    # the fork's ashmem_memfd.c.
    export CPPFLAGS="-I$TALLOC_INSTALL/include -Wno-implicit-function-declaration"
    export LDFLAGS="-L$TALLOC_INSTALL/lib -Wl,-z,max-page-size=16384"
    # The loader is linked with LOADER_LDFLAGS only (GNUmakefile:301) and
    # never sees the global LDFLAGS above, so the same flag must be passed
    # through that channel too. Without it the loader links at the
    # toolchain's default 4 KB alignment on CI (run #14) and the verify
    # step below fails it, even though the main proot binary is fine.
    export LOADER_LDFLAGS="-Wl,-z,max-page-size=16384"
    make -j"$(nproc)" proot \
        CC="$TC/aarch64-linux-android$ANDROID_API-clang" \
        LD="$TC/aarch64-linux-android$ANDROID_API-clang" \
        STRIP="$TC/llvm-strip" OBJCOPY="$TC/llvm-objcopy" \
        OBJDUMP="$TC/llvm-objdump" AR="$TC/llvm-ar" \
        WITHOUT_PYTHON=1
)
"$TC/llvm-strip" "$WORK/proot/src/proot" "$WORK/proot/src/loader/loader"

# --- verify + install ------------------------------------------------------
for bin in "$WORK/proot/src/proot" "$WORK/proot/src/loader/loader"; do
    bad=$(readelf -lW "$bin" | awk '/LOAD/ && $NF != "0x4000" {print $0}')
    if [ -n "$bad" ]; then
        echo "build-proot: $bin is NOT 16 KB aligned:" >&2
        echo "$bad" >&2
        exit 1
    fi
done
# NOTE: process substitution (not a pipe) so that grep -q exiting early
# cannot kill strings with SIGPIPE and trip `set -o pipefail`.
if ! grep -qF "$PROOT_VERSION" < <(strings "$WORK/proot/src/proot"); then
    echo "build-proot: proot version string $PROOT_VERSION not found" >&2
    exit 1
fi

mkdir -p "$OUT_DIR"
cp "$WORK/proot/src/proot" "$OUT_DIR/libproot.so"
cp "$WORK/proot/src/loader/loader" "$OUT_DIR/libproot-loader.so"
echo "build-proot: OK"
sha256sum "$OUT_DIR/libproot.so" "$OUT_DIR/libproot-loader.so"
ls -la "$OUT_DIR/libproot.so" "$OUT_DIR/libproot-loader.so"
