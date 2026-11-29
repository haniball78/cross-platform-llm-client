package com.orailnoor.privatelm

/**
 * Spawns the guest session with posix_spawn instead of fork().
 *
 * fork() from the Flutter/Dart process is unreliable (proven
 * on-device 2026-11-29: the guest session dies silently right after
 * proot's bind setup, the PTY session exits 255, and a
 * ProcessBuilder fork can hang forever inside builder.start(); the
 * same proot/guest/argv/env works fine from a plain C process).
 * posix_spawn is the spawn path Android documents for multithreaded
 * apps: it creates the child without running the parent's atfork
 * handlers in a forked copy.
 *
 * The native methods live in cpp/termux_pty.c (libtermux.so, the
 * same library GuestPty uses). spawnPipes mirrors ProcessBuilder
 * with redirectErrorStream(true): one stdin pipe (parent writes)
 * and one stdout pipe (parent reads, stderr merged into it).
 * The returned fds are owned by the caller — adopt them into
 * ParcelFileDescriptors and close exactly once (see GuestSession).
 */
object GuestSpawn {
    init {
        System.loadLibrary("termux")
    }

    const val SIGTERM = 15
    const val SIGKILL = 9

    /** Still running (the waitPid sentinel). */
    const val RUNNING = -2

    /**
     * Spawns [argv] with [env]. Returns the child pid, or -1 on
     * failure. [outFds] gets [stdinWriteFd, stdoutReadFd] on
     * success, [-1, -1] on failure.
     */
    @JvmStatic external fun spawnPipes(
        argv: Array<String>,
        env: Array<String>,
        outFds: IntArray,
    ): Int

    /**
     * Non-blocking waitpid: [RUNNING] while the child is still
     * running, -1 on error (e.g. already reaped), otherwise the
     * exit code, or -signal when the child was killed by a signal.
     */
    @JvmStatic external fun waitPid(pid: Int): Int

    /** Sends [sig] to [pid]. Returns 0 on success, -1 on failure. */
    @JvmStatic external fun killPid(pid: Int, sig: Int): Int
}
