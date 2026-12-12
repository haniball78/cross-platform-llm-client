#!/usr/bin/env bash
# Apply MindLoca's local stable-diffusion.cpp patch to the pinned
# submodule checkout. The submodule is upstream leejet/stable-diffusion.cpp;
# our changes (cooperative generation cancel + decode-only VAE/TAE encode
# guards) cannot be committed there, so they live as a patch in this repo
# and are applied before every native build (CI, GPU backend script, and
# Gradle's CMake configure for the CPU variant). Idempotent: a checkout
# that already has the patch is left untouched; a checkout where the
# patch neither applies nor reverse-applies fails the build loudly
# instead of silently shipping an uncancellable/crash-prone library.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SD_DIR="$REPO_ROOT/local_plugins/sd_flutter_android/android/src/main/cpp/stable-diffusion.cpp"
PATCH="$REPO_ROOT/patches/stable-diffusion-cancel-encode-guard.patch"

[ -d "$SD_DIR" ] || { echo "apply-sd-patches: submodule missing at $SD_DIR" >&2; exit 1; }
[ -f "$PATCH" ] || { echo "apply-sd-patches: patch missing at $PATCH" >&2; exit 1; }
command -v git >/dev/null 2>&1 || { echo "apply-sd-patches: git not found" >&2; exit 1; }

if git -C "$SD_DIR" apply --reverse --check "$PATCH" >/dev/null 2>&1; then
    echo "apply-sd-patches: already applied"
    exit 0
fi
if git -C "$SD_DIR" apply --check "$PATCH" >/dev/null 2>&1; then
    git -C "$SD_DIR" apply "$PATCH"
    echo "apply-sd-patches: applied $PATCH"
    exit 0
fi
echo "apply-sd-patches: patch neither applies nor is already applied;" >&2
echo "the pinned stable-diffusion.cpp submodule has drifted — update" >&2
echo "patches/stable-diffusion-cancel-encode-guard.patch" >&2
exit 1
