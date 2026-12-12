#!/usr/bin/env bash
# Symbol gate: fail if an APK's packaged stable-diffusion libraries
# lack the FFI exports the Dart side looks up.
#
# Why this exists (2026-12-12): a stale prebuilt libsd_jni.so shipped
# in the APK without sd_ffi_generate_img2img; every image load threw
# at FFI lookup while CI stayed green, because nothing ever inspected
# the packaged native libraries. This gate inspects them.
#
# Usage: bash scripts/check-sd-symbols.sh path/to/app.apk
# Requires: unzip (or python3), nm or llvm-nm (NDK's is found
# automatically when on PATH via ANDROID_HOME / ~/Android).
set -euo pipefail

APK="${1:?usage: check-sd-symbols.sh path/to/app.apk}"
[ -f "$APK" ] || { echo "check-sd-symbols: no such file: $APK" >&2; exit 2; }

NM=""
if command -v llvm-nm >/dev/null 2>&1; then
    NM="llvm-nm"
elif command -v nm >/dev/null 2>&1; then
    NM="nm"
else
    for base in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "$HOME/Android"; do
        [ -n "$base" ] && [ -d "$base/ndk" ] || continue
        cand="$(ls -d "$base"/ndk/*/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-nm 2>/dev/null | sort -V | tail -1 || true)"
        [ -n "$cand" ] && { NM="$cand"; break; }
    done
fi
[ -n "$NM" ] || { echo "check-sd-symbols: nm/llvm-nm not found" >&2; exit 2; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
python3 - "$APK" "$TMP" <<'PYEOF'
import sys, zipfile
apk, out = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(apk) as z:
    for name in z.namelist():
        base = name.rsplit('/', 1)[-1]
        if name.startswith('lib/') and base.startswith('libsd_jni') and base.endswith('.so'):
            dest = out + '/' + name.replace('/', '__')
            with open(dest, 'wb') as f:
                f.write(z.read(name))
            print(dest)
PYEOF

REQUIRED="sd_ffi_init_ex sd_ffi_generate sd_ffi_generate_img2img sd_ffi_set_vae_decode_only sd_ffi_begin_generation sd_ffi_request_cancel sd_ffi_cancel_requested"
fail=0
found=0
for lib in "$TMP"/*.so; do
    [ -e "$lib" ] || continue
    found=1
    name="$(basename "$lib" | sed 's/__/\//g')"
    exports="$("$NM" -D --defined-only "$lib" 2>/dev/null || true)"
    for sym in $REQUIRED; do
        if printf '%s\n' "$exports" | grep -q " T $sym\$"; then
            echo "OK   $name exports $sym"
        else
            echo "FAIL $name MISSING export $sym" >&2
            fail=1
        fi
    done
done
[ "$found" = 1 ] || { echo "check-sd-symbols: no libsd_jni*.so in $APK" >&2; exit 1; }
# The arm64 GPU variants must be present: a build that skipped
# scripts/build-sd-backends.sh would otherwise pass with CPU only
# and silently lose GPU image generation.
for variant in libsd_jni_vulkan.so libsd_jni_opencl.so; do
    if ls "$TMP"/*arm64-v8a__"$variant" >/dev/null 2>&1; then
        echo "OK   lib/arm64-v8a/$variant present"
    else
        echo "FAIL lib/arm64-v8a/$variant MISSING from APK (run scripts/build-sd-backends.sh)" >&2
        fail=1
    fi
done
[ "$fail" = 0 ] || { echo "check-sd-symbols: FAILED for $APK" >&2; exit 1; }
echo "check-sd-symbols: all packaged SD libraries OK in $APK"
