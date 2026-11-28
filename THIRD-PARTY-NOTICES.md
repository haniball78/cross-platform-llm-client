# Third-party notices

PrivateLM itself is licensed under the GNU General Public License v3.0
(see `LICENSE`). The components below are shipped with the app under
their own licenses.

## proot 5.5.0 — GPL-2.0-or-later

Runs the Ubuntu guest (fake root, bind mounts, no real root needed).
Source: <https://github.com/proot-me/proot> (commit `25dc6a31`, the
v5.5.0 release-prep commit). Built from source for aarch64 Android by
`scripts/build-proot.sh` — never from a prebuilt binary. The script
cross-compiles talloc 2.4.2 (see below) and links it statically, so the
shipped `libproot.so` needs only the system `libc`/`libdl`.

## talloc 2.4.2 — GPL-3.0

proot's only library dependency, statically linked into `libproot.so`.
Source: <https://www.samba.org/ftp/talloc/talloc-2.4.2.tar.gz>
(sha256 `85ecf9e465e20f98f9950a52e9a411e14320bc555fa257d87697b7e7a9b1d8a6`).

## Termux `termux.c` (PTY bridge) — GPL-3.0

The terminal tab's native PTY layer (`libtermux.so`) is the Termux
`termux.c` JNI file, vendored as `android/app/src/main/cpp/termux_pty.c`
from <https://github.com/termux/termux-app>
(`terminal-emulator/src/main/jni/termux.c`). Only change: the JNI class
was renamed `com.termux.terminal.JNI` → `com.orailnoor.privatelm.GuestPty`.

## Ubuntu base 22.04 (guest system) — various free licenses (mostly GPL)

The Linux guest is a stock Ubuntu base image, downloaded as a tarball
and extracted unchanged at first run — no Ubuntu code was modified.
Image: <https://cdimage.ubuntu.com/ubuntu-base/releases/22.04/release/ubuntu-base-22.04-base-arm64.tar.gz>
(27,660,560 bytes; sha256 pinned in `GuestSetup.kt` and verified at
first run and in CI). Ubuntu is a collection of free software; see
`/usr/share/doc/*/copyright` inside the guest for per-package terms.

## xterm2 5.5.0 — MIT

The terminal tab's Flutter terminal widget.
Copyright (c) 2020 xuty. <https://pub.dev/packages/xterm2>

## Kadb 1.2.1 — Apache License 2.0

The wireless-ADB client used for pairing and shell access.
<https://github.com/flyfishxu/kadb>
