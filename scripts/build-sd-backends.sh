#!/usr/bin/env bash
# Build the arm64 GPU variants of the stable-diffusion JNI library
# (libsd_jni_vulkan.so, libsd_jni_opencl.so) FROM SOURCE and drop them
# into the sd_flutter_android plugin's jniLibs dir.
#
# Why this exists (2026-12-12): the GPU variants used to be committed
# prebuilts built once by hand in WSL. They silently went stale: the
# face-fix build added sd_ffi_generate_img2img to the wrapper, the
# prebuilts never got it, and the eager FFI lookup then broke EVERY
# image load on the phone while CI stayed green. The CPU variant
# (libsd_jni.so) is built fresh by Gradle's CMake externalNativeBuild
# on every build; the GPU variants need separate CMake configurations
# (SD_VULKAN / SD_OPENCL change the ggml backend), so they are built
# here — same precedent as scripts/build-proot.sh: never ship a
# committed binary for code that lives in this repo.
#
# The outputs are gitignored. CI runs this before `flutter build apk`;
# run it once after a fresh clone for local builds. The script fails
# if a built library lacks a required FFI export, so a stale or
# mis-built variant can never reach an APK unnoticed.
#
# Requirements: cmake, make (or ninja), python3, curl, tar, a host
# C++ compiler (ggml-vulkan builds a host shader generator), and an
# Android NDK (ANDROID_NDK_HOME, or $ANDROID_HOME/ndk, or ~/Android).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PLUGIN_ANDROID="$REPO_ROOT/local_plugins/sd_flutter_android/android"
# Cooperative cancel + decode-only encode guards live as a patch over the
# pinned sd.cpp submodule; apply before configuring any variant.
bash "$REPO_ROOT/scripts/apply-sd-patches.sh"
OUT_DIR="$PLUGIN_ANDROID/src/main/jniLibs/arm64-v8a"
# Build dir under the repo's gitignored build/ — /tmp may be a small
# tmpfs (512 MB here) and the two variants need gigabytes of objects.
BUILD_BASE="${SD_BACKENDS_BUILD_DIR:-$REPO_ROOT/build/sd-backends}"
ANDROID_ABI="arm64-v8a"
ANDROID_PLATFORM="android-28"

# Vulkan-Headers (vulkan.hpp) is not vendored in the repo. Pin an exact
# release and verify its hash, like build-proot.sh pins talloc.
VULKAN_HEADERS_VERSION="1.3.290"
VULKAN_HEADERS_SHA256="f38a653bf93cab7a2a229a53d2d53b1cba9a2819e4c0a7de13c54085bde9bcf5"
VULKAN_HEADERS_URL="https://github.com/KhronosGroup/Vulkan-Headers/archive/refs/tags/v${VULKAN_HEADERS_VERSION}.tar.gz"

for tool in cmake python3 curl tar readelf; do
    command -v "$tool" >/dev/null 2>&1 || { echo "build-sd-backends: missing required tool: $tool" >&2; exit 1; }
done
if command -v ninja >/dev/null 2>&1; then
    GENERATOR="Ninja"
elif command -v make >/dev/null 2>&1; then
    GENERATOR="Unix Makefiles"
else
    echo "build-sd-backends: need ninja or make" >&2; exit 1
fi

# --- find NDK -------------------------------------------------------------
NDK=""
for cand in "${ANDROID_NDK_HOME:-}" "${ANDROID_NDK:-}" \
            "${ANDROID_HOME:-}/ndk/28.2.13676358" \
            "${ANDROID_SDK_ROOT:-}/ndk/28.2.13676358" \
            "$HOME/Android/ndk/28.2.13676358"; do
    if [ -n "$cand" ] && [ -d "$cand/toolchains/llvm/prebuilt/linux-x86_64/bin" ]; then
        NDK="$cand"; break
    fi
done
if [ -z "$NDK" ]; then
    for base in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "$HOME/Android"; do
        [ -n "$base" ] && [ -d "$base/ndk" ] || continue
        cand="$(ls -d "$base"/ndk/*/ 2>/dev/null | sort -V | tail -1 || true)"
        if [ -n "$cand" ] && [ -d "${cand}toolchains/llvm/prebuilt/linux-x86_64/bin" ]; then
            NDK="${cand%/}"; break
        fi
    done
fi
[ -n "$NDK" ] || { echo "build-sd-backends: Android NDK not found" >&2; exit 1; }
echo "build-sd-backends: NDK $NDK, generator $GENERATOR"

TOOLCHAIN="$NDK/build/cmake/android.toolchain.cmake"
LLVM_BIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
JOBS="$(nproc 2>/dev/null || echo 2)"
[ "$JOBS" -gt 4 ] && JOBS=4

mkdir -p "$OUT_DIR" "$BUILD_BASE"

COMMON_ARGS=(
    -G "$GENERATOR"
    -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN"
    -DANDROID_ABI="$ANDROID_ABI"
    -DANDROID_PLATFORM="$ANDROID_PLATFORM"
    -DANDROID_STL=c++_shared
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_CXX_FLAGS="-std=c++17 -O3 -fvisibility=hidden"
    -DSD_BUILD_EXAMPLES=OFF
    -DSD_BUILD_SHARED_LIBS=OFF
    -DGGML_OPENMP=OFF
)

build_variant() {
    local name="$1"; shift
    local build_dir="$BUILD_BASE/$name"
    echo "=== building $name variant ==="
    cmake -S "$PLUGIN_ANDROID" -B "$build_dir" "${COMMON_ARGS[@]}" "$@"
    cmake --build "$build_dir" --target sd_jni -j "$JOBS"
    cp "$build_dir/libsd_jni_${name}.so" "$OUT_DIR/libsd_jni_${name}.so"
    "$LLVM_BIN/llvm-strip" --strip-debug "$OUT_DIR/libsd_jni_${name}.so"
    echo "=== $name OK: $(stat -c%s "$OUT_DIR/libsd_jni_${name}.so") bytes ==="
}

# --- Vulkan variant -------------------------------------------------------
VK_HEADERS_DIR="$BUILD_BASE/Vulkan-Headers-$VULKAN_HEADERS_VERSION"
if [ ! -f "$VK_HEADERS_DIR/include/vulkan/vulkan.hpp" ]; then
    echo "=== fetching Vulkan-Headers $VULKAN_HEADERS_VERSION ==="
    curl -fsSL "$VULKAN_HEADERS_URL" -o "$BUILD_BASE/vulkan-headers.tar.gz"
    echo "$VULKAN_HEADERS_SHA256  $BUILD_BASE/vulkan-headers.tar.gz" | sha256sum -c -
    tar xzf "$BUILD_BASE/vulkan-headers.tar.gz" -C "$BUILD_BASE"
fi
build_variant vulkan \
    -DSD_VULKAN=ON -DSD_OPENCL=OFF \
    -DSD_JNI_OUTPUT_NAME=sd_jni_vulkan \
    -DVULKAN_HEADERS_DIR="$VK_HEADERS_DIR/include"

# --- OpenCL variant -------------------------------------------------------
# Headers are vendored (cpp/opencl_headers/CL). The link needs a stub
# libOpenCL.so with the right SONAME; the real library is the phone's
# system OpenCL, resolved at runtime.
OPENCL_STUB_DIR="$BUILD_BASE/opencl-stub"
mkdir -p "$OPENCL_STUB_DIR"
cat > "$OPENCL_STUB_DIR/opencl_stub.c" <<'EOF'
#include <stdint.h>
typedef void * cl_platform_id; typedef void * cl_device_id;
typedef void * cl_context; typedef void * cl_command_queue;
typedef void * cl_mem; typedef void * cl_program; typedef void * cl_kernel;
typedef void * cl_event; typedef int32_t cl_int; typedef uint32_t cl_uint;
typedef uint64_t cl_ulong; typedef uintptr_t cl_bitfield;
typedef cl_bitfield cl_mem_flags; typedef cl_bitfield cl_command_queue_properties;
typedef intptr_t cl_context_properties; typedef intptr_t cl_mem_properties;
typedef intptr_t cl_device_type; typedef uint32_t cl_bool;
cl_int clBuildProgram(cl_program p, cl_uint n, const cl_device_id *d, const char *o, void (*cb)(cl_program, void *), void *u) { return 0; }
cl_mem clCreateBuffer(cl_context c, cl_mem_flags f, uintptr_t s, void *h, cl_int *e) { return 0; }
cl_mem clCreateBufferWithProperties(cl_context c, const cl_mem_properties *p, cl_mem_flags f, uintptr_t s, void *h, cl_int *e) { return 0; }
cl_command_queue clCreateCommandQueue(cl_context c, cl_device_id d, cl_command_queue_properties p, cl_int *e) { return 0; }
cl_context clCreateContext(const cl_context_properties *p, cl_uint n, const cl_device_id *d, void (*cb)(const char *, const void *, uintptr_t, void *), void *u, cl_int *e) { return 0; }
cl_mem clCreateImage(cl_context c, cl_mem_flags f, const void *fmt, const void *desc, void *h, cl_int *e) { return 0; }
cl_kernel clCreateKernel(cl_program p, const char *n, cl_int *e) { return 0; }
cl_program clCreateProgramWithSource(cl_context c, cl_uint n, const char **s, const uintptr_t *l, cl_int *e) { return 0; }
cl_mem clCreateSubBuffer(cl_mem b, cl_mem_flags f, cl_uint t, const void *i, cl_int *e) { return 0; }
cl_int clEnqueueBarrierWithWaitList(cl_command_queue q, cl_uint n, const cl_event *w, cl_event *e) { return 0; }
cl_int clEnqueueCopyBuffer(cl_command_queue q, cl_mem s, cl_mem d, uintptr_t so, uintptr_t dof, uintptr_t cb, cl_uint n, const cl_event *w, cl_event *e) { return 0; }
cl_int clEnqueueFillBuffer(cl_command_queue q, cl_mem b, const void *p, uintptr_t ps, uintptr_t o, uintptr_t s, cl_uint n, const cl_event *w, cl_event *e) { return 0; }
cl_int clEnqueueMarkerWithWaitList(cl_command_queue q, cl_uint n, const cl_event *w, cl_event *e) { return 0; }
cl_int clEnqueueNDRangeKernel(cl_command_queue q, cl_kernel k, cl_uint wd, const uintptr_t *gwo, const uintptr_t *gws, const uintptr_t *lws, cl_uint n, const cl_event *w, cl_event *e) { return 0; }
cl_int clEnqueueReadBuffer(cl_command_queue q, cl_mem b, cl_bool block, uintptr_t o, uintptr_t s, void *p, cl_uint n, const cl_event *w, cl_event *e) { return 0; }
cl_int clEnqueueWriteBuffer(cl_command_queue q, cl_mem b, cl_bool block, uintptr_t o, uintptr_t s, const void *p, cl_uint n, const cl_event *w, cl_event *e) { return 0; }
cl_int clFinish(cl_command_queue q) { return 0; }
cl_int clFlush(cl_command_queue q) { return 0; }
cl_int clGetDeviceIDs(cl_platform_id p, cl_device_type t, cl_uint n, cl_device_id *d, cl_uint *c) { return 0; }
cl_int clGetDeviceInfo(cl_device_id d, cl_uint p, uintptr_t s, void *v, uintptr_t *r) { return 0; }
cl_int clGetKernelWorkGroupInfo(cl_kernel k, cl_device_id d, cl_uint p, uintptr_t s, void *v, uintptr_t *r) { return 0; }
cl_int clGetPlatformIDs(cl_uint n, cl_platform_id *p, cl_uint *c) { return 0; }
cl_int clGetPlatformInfo(cl_platform_id p, cl_uint name, uintptr_t s, void *v, uintptr_t *r) { return 0; }
cl_int clGetProgramBuildInfo(cl_program p, cl_device_id d, cl_uint name, uintptr_t s, void *v, uintptr_t *r) { return 0; }
cl_int clReleaseContext(cl_context c) { return 0; }
cl_int clReleaseEvent(cl_event e) { return 0; }
cl_int clReleaseMemObject(cl_mem m) { return 0; }
cl_int clReleaseProgram(cl_program p) { return 0; }
cl_int clSetKernelArg(cl_kernel k, cl_uint i, uintptr_t s, const void *v) { return 0; }
cl_int clWaitForEvents(cl_uint n, const cl_event *e) { return 0; }
EOF
"$LLVM_BIN/aarch64-linux-android28-clang" -shared -Wl,-soname,libOpenCL.so \
    -o "$OPENCL_STUB_DIR/libOpenCL.so" "$OPENCL_STUB_DIR/opencl_stub.c"
build_variant opencl \
    -DSD_VULKAN=OFF -DSD_OPENCL=ON \
    -DSD_JNI_OUTPUT_NAME=sd_jni_opencl \
    -DOpenCL_INCLUDE_DIRS="$PLUGIN_ANDROID/src/main/cpp/opencl_headers" \
    -DOpenCL_LIBRARIES="$OPENCL_STUB_DIR/libOpenCL.so"

# --- verify exports + alignment -------------------------------------------
# Every shipped variant must export the full FFI surface the Dart side
# looks up. A missing export here is exactly the 2026-12-12 breakage.
for lib in libsd_jni_vulkan.so libsd_jni_opencl.so; do
    exports="$("$LLVM_BIN/llvm-nm" -D --defined-only "$OUT_DIR/$lib")"
    for sym in sd_ffi_init_ex sd_ffi_generate sd_ffi_generate_img2img sd_ffi_set_vae_decode_only sd_ffi_begin_generation sd_ffi_request_cancel sd_ffi_cancel_requested; do
        printf '%s\n' "$exports" | grep -q " T $sym\$" \
            || { echo "build-sd-backends: $lib MISSING export $sym" >&2; exit 1; }
    done
    bad="$(readelf -lW "$OUT_DIR/$lib" | awk '/LOAD/ && $NF != "0x4000"')"
    [ -z "$bad" ] || { echo "build-sd-backends: $lib NOT 16 KB aligned:" >&2; echo "$bad" >&2; exit 1; }
    echo "$lib: exports + 16 KB alignment OK"
done
case "$(readelf -d "$OUT_DIR/libsd_jni_opencl.so")" in
    *'NEEDED'*'libOpenCL.so'*) ;;
    *) echo "build-sd-backends: libsd_jni_opencl.so does not NEED libOpenCL.so" >&2; exit 1 ;;
esac
case "$(readelf -d "$OUT_DIR/libsd_jni_vulkan.so")" in
    *'NEEDED'*'libvulkan.so'*) ;;
    *) echo "build-sd-backends: libsd_jni_vulkan.so does not NEED libvulkan.so" >&2; exit 1 ;;
esac
echo "build-sd-backends: done"
ls -l "$OUT_DIR"/libsd_jni_vulkan.so "$OUT_DIR"/libsd_jni_opencl.so
