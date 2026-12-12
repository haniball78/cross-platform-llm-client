package com.orailnoor.privatelm

import android.content.Context
import android.os.ParcelFileDescriptor
import android.os.StatFs
import android.system.Os
import java.io.BufferedReader
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStreamReader
import java.nio.charset.StandardCharsets
import java.nio.file.Files

/**
 * The Ubuntu guest: one persistent proot session running /bin/bash,
 * plus file access into the guest rootfs and the shared folders.
 *
 * The guest runs as fake root inside proot (-0) — on the host it is
 * still the app UID. proot and its loader ship as native libraries
 * (libproot.so / libproot-loader.so) so they stay executable under
 * targetSdk 35; PROOT_LOADER points proot at the loader.
 *
 * Shared folders (proot -b binds, host <-> guest):
 *   app filesDir/shared  <-> /phone   (private to this app)
 *   app external files   <-> /sdcard  (visible to the user)
 *   /sdcard/PrivateLM    <-> /shared  (when the app can create it)
 */
object GuestSession {
    const val GUEST_DIR = "linux-guest"
    const val SHARED_DIR = "shared"
    const val AGENT_HOME = "/home/agent"
    const val READY_MARKER = "guest-ready"
    const val PACKAGES_MARKER = "guest-packages-installed"
    const val MAX_OUTPUT_CHARS = 4000
    const val MAX_WRITE_BYTES = 100 * 1024
    private const val SENTINEL = "__PRIVATELM_GUEST_DONE__"
    private const val DEFAULT_TIMEOUT_SECONDS = 30L
    // installPackages() asks for 300s for apt-get install; the cap must
    // not silently cut it to 120s (that produced ready_no_packages).
    private const val MAX_TIMEOUT_SECONDS = 300L

    fun guestRoot(context: Context): File = File(context.filesDir, GUEST_DIR)
    fun sharedDir(context: Context): File =
        File(context.filesDir, SHARED_DIR).apply { mkdirs() }

    fun prootBinary(context: Context): File =
        File(context.applicationInfo.nativeLibraryDir, "libproot.so")

    fun prootLoader(context: Context): File =
        File(context.applicationInfo.nativeLibraryDir, "libproot-loader.so")

    private fun prootTmpDir(context: Context): File =
        File(context.cacheDir, "proot-tmp").apply { mkdirs() }

    private fun emptyDir(context: Context): File =
        File(context.filesDir, "linux-empty").apply { mkdirs() }

    fun isInstalled(context: Context): Boolean {
        return File(guestRoot(context), READY_MARKER).isFile &&
            File(guestRoot(context), "bin/bash").isFile
    }

    fun packagesInstalled(context: Context): Boolean =
        File(guestRoot(context), PACKAGES_MARKER).isFile

    fun freeBytes(context: Context): Long =
        try {
            StatFs(context.filesDir.path).availableBytes
        } catch (_: Exception) {
            0L
        }

    /** proot argv for a guest command; [guestCommand] runs as fake root. */
    fun guestArgv(context: Context, guestCommand: List<String>): List<String> {
        val root = guestRoot(context)
        val cmd = mutableListOf(
            prootBinary(context).path,
            "--kill-on-exit",
            "--kernel-release=5.15.0",
            "-0",
            // Android FUSE denies link(2) in app data. proot's
            // --link2symlink emulates hardlinks with symlinks, which is
            // exactly what dpkg needs for its backup links and
            // status-old (proot-distro passes this flag for the same
            // reason). Proven on-device 2026-11-30 with the SHIPPED
            // libproot.so: `ln` fails Permission denied without -l,
            // succeeds with it; `dpkg -i libexpat1.deb` then installs
            // cleanly and python3/git/node/bash all run. Add the flag
            // to BOTH sessions (agent pipes and terminal PTY share
            // this argv), so a normal apt-get install works again.
            "-l",
            "-r", root.path,
            "-w", AGENT_HOME,
        )
        fun bind(spec: String) {
            cmd.add("-b")
            cmd.add(spec)
        }
        bind("/dev")
        bind("/proc")
        bind("/sys")
        bind("/dev/urandom:/dev/random")
        // No /proc/self/fd binds (/dev/fd, /dev/stdin, /dev/stdout,
        // /dev/stderr): they are the only thing proot ever complains
        // about ("can't sanitize binding /proc/self/fd/N: No such
        // file or directory" is the only output before the silent
        // death on-device 2026-11-29), and the guest does not need
        // them for bash or apt. Dropping them removes the complaint.
        bind("${emptyDir(context).path}:/sys/fs/selinux")
        // Android system binds — REQUIRED for the guest program to
        // start at all. Found 2026-11-29 by bisecting proot's argv
        // against the phone's working Debian (proot-distro): our
        // minimal argv (only /dev /proc /sys) made proot fail with
        // `execve("/usr/bin/bash"): No such file or directory`
        // (exit 1, both our proot AND Termux's own proot), while the
        // same argv plus these system binds runs bash fine. The
        // sysdata/proc binds did NOT fix it; the Android system
        // binds did. Only bind a path when it exists on this device.
        for (systemPath in listOf(
            "/system", "/vendor", "/apex", "/odm", "/product",
            "/system_ext",
            "/linkerconfig/ld.config.txt",
            "/linkerconfig/com.android.art/ld.config.txt",
            "/data/app", "/data/dalvik-cache",
            "/data/misc/apexdata/com.android.art/dalvik-cache",
        )) {
            if (File(systemPath).exists()) bind(systemPath)
        }
        // Shared memory as a plain directory (proot-distro binds a
        // real shm dir; the guest only needs a writable /dev/shm).
        bind("${emptyDir(context).path}:/dev/shm")
        // DNS: bind the host resolv.conf when it actually names a
        // nameserver; otherwise the guest gets public nameservers
        // written into its own resolv.conf by ensureGuestDns().
        if (hostResolvHasNameserver()) {
            bind("/etc/resolv.conf:/etc/resolv.conf")
        }
        bind("${sharedDir(context).path}:/phone")
        context.getExternalFilesDir(null)?.let { bind("${it.path}:/sdcard") }
        val publicShared = File("/sdcard/PrivateLM")
        if (publicShared.isDirectory || runCatching { publicShared.mkdirs() }.getOrDefault(false)) {
            bind("${publicShared.path}:/shared")
        }
        cmd.addAll(guestCommand)
        return cmd
    }

    fun guestEnv(context: Context): Array<String> = arrayOf(
        "PROOT_LOADER=${prootLoader(context).path}",
        "PROOT_TMP_DIR=${prootTmpDir(context).path}",
        "HOME=$AGENT_HOME",
        "USER=root",
        "LOGNAME=root",
        "TERM=xterm-256color",
        "LANG=C.UTF-8",
        "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
    )

    /**
     * Guest DNS. Android keeps DNS in system properties, so the host
     * /etc/resolv.conf usually does not exist; the stock Ubuntu
     * tarball ships an empty /etc/resolv.conf, so without either the
     * guest has no DNS at all and apt-get can never work (proven
     * on-device 2026-11-29: the guest's /etc/resolv.conf was empty,
     * getent hosts archive.ubuntu.com failed). The guest gets DNS one
     * of two ways: the host file is bind-mounted when it names a
     * nameserver (see guestArgv), or public nameservers are written
     * into the guest's own file by [ensureGuestDns].
     */
    private const val FALLBACK_DNS = "nameserver 1.1.1.1\nnameserver 8.8.8.8\n"

    fun hostResolvHasNameserver(): Boolean = try {
        File("/etc/resolv.conf").takeIf { it.isFile }?.readLines()
            ?.any { it.trim().startsWith("nameserver") } == true
    } catch (_: Exception) {
        false
    }

    fun guestResolvHasNameserver(context: Context): Boolean = try {
        File(guestRoot(context), "etc/resolv.conf").takeIf { it.isFile }
            ?.readLines()?.any { it.trim().startsWith("nameserver") } == true
    } catch (_: Exception) {
        false
    }

    /**
     * Ubuntu's ELF interpreter is /lib/ld-linux-aarch64.so.1. Some
     * .debs extract their own /lib/aarch64-linux-gnu tree and delete
     that symlink; after that proot cannot start ANY guest command
     ("execve /usr/bin/bash: No such file or directory" — the
     interpreter, not bash, is missing), so even a retry from the
     Terminal tab dies. Recreate the symlink on the host filesystem
     BEFORE spawning proot: a broken guest cannot repair itself
     from inside, because every external command needs the loader.
     */
    fun ensureGuestLoader(context: Context) {
        val libDir = File(guestRoot(context), "lib")
        val link = File(libDir, "ld-linux-aarch64.so.1")
        // Files.exists() follows the link: a dangling symlink must be
        // replaced, not accepted as "already there" (a partial install
        // can leave the link pointing at a library that never landed).
        if (Files.exists(link.toPath())) return
        runCatching {
            link.parentFile?.mkdirs()
            Files.deleteIfExists(link.toPath())
            val target = if (Files.isSymbolicLink(libDir.toPath())) {
                "aarch64-linux-gnu/ld-linux-aarch64.so.1"
            } else {
                "../usr/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1"
            }
            Os.symlink(target, link.path)
        }
    }

    /**
     * The guest already runs as fake root (-0), and Debian's `sudo`
     * is not in our package set. Without a shim, the natural command
     * `sudo apt update` fails with "sudo: command not found" — which
     * looks exactly like a broken guest (seen on-device 2026-11-30).
     * A one-line passthrough makes those commands work; it runs the
     * command directly, which is already root inside proot.
     */
    fun ensureSudoShim(context: Context) {
        val script = "#!/bin/sh\nexec \"\$@\"\n"
        val file = File(guestRoot(context), "usr/local/bin/sudo")
        if (file.isFile && runCatching { file.readText() }.getOrNull() == script) return
        runCatching {
            file.parentFile?.mkdirs()
            file.writeText(script)
            Os.chmod(file.path, 493) // 0755 — Os.chmod takes decimal mode bits
        }
    }

    /**
     * Makes sure the guest can resolve names. Returns a short note
     * for the setup/start log: "bind" when the host resolv.conf is
     * usable (it is bind-mounted by guestArgv), "already" when the
     * guest file already names a server, "fallback" when public
     * nameservers were written into the guest file, "failed" when the
     * write failed. Idempotent: only writes when the guest file has
     * no nameserver line.
     */
    fun ensureGuestDns(context: Context): String {
        if (hostResolvHasNameserver()) return "bind"
        if (guestResolvHasNameserver(context)) return "already"
        return try {
            val file = File(guestRoot(context), "etc/resolv.conf")
            file.parentFile?.mkdirs()
            file.writeText(FALLBACK_DNS)
            "fallback"
        } catch (_: Exception) {
            "failed"
        }
    }

    // ── Persistent bash session (pipes, no PTY) ──────────────────────

    private val sessionLock = Object()
    // The session is spawned with posix_spawn (GuestSpawn), not
    // ProcessBuilder — fork() from the Flutter/Dart process is
    // unreliable (see GuestSpawn). The pid and the two pipe fds are
    // owned here: each fd lives in exactly one ParcelFileDescriptor
    // and is closed exactly once, by stopLocked (the fdsan rule from
    // GuestPty — never close the raw fd or a stream built on it).
    private var guestPid: Int = -1
    private var lastExitCode: Int? = null
    private var stdinPfd: ParcelFileDescriptor? = null
    private var stdoutPfd: ParcelFileDescriptor? = null
    private var writer: java.io.BufferedWriter? = null
    private val output = StringBuilder()
    private var readerThread: Thread? = null
    @Volatile private var sessionAlive = false

    /**
     * Set by [requestInterrupt]; [execute] checks it in its wait loop.
     * Reset at the start of every execute so a stale cancel never
     * kills the next command.
     */
    @Volatile private var interruptRequested = false

    /**
     * Interrupts the running guest command: sends Ctrl-C to the bash
     * and wakes the waiting execute, which restarts the session and
     * reports the command as cancelled. Safe to call from any thread:
     * execute only reads (never writes) while it waits, and the
     * writer access is null-guarded.
     */
    fun requestInterrupt() {
        interruptRequested = true
        try {
            writer?.write(0x03)
            writer?.flush()
        } catch (_: Exception) {
        }
        synchronized(sessionLock) { sessionLock.notifyAll() }
    }

    /**
     * Starts the bash session when needed. Returns false when the
     * guest is not installed or proot cannot start.
     */
    fun ensureStarted(context: Context): Boolean {
        synchronized(sessionLock) {
            if (sessionAlive && guestPid > 0) return true
            stopLocked()
            if (!isInstalled(context)) return false
            if (!prootBinary(context).isFile || !prootLoader(context).isFile) return false
            // Already-installed guests never re-run setup, so make
            // sure DNS and the ELF loader symlink are in place here
            // too (idempotent, tiny checks — see ensureGuestDns and
            // ensureGuestLoader).
            ensureGuestDns(context)
            ensureGuestLoader(context)
            ensureSudoShim(context)
            return try {
                // posix_spawn, not ProcessBuilder (fork). See
                // GuestSpawn: fork() from this process kills the
                // child or hangs the spawn itself.
                // Start at -1: if the JNI out-parameter write ever fails,
                // the guard below rejects the fds instead of adopting
                // stdin/stdout (IntArray(2) defaults to [0, 0]).
                val outFds = intArrayOf(-1, -1)
                val pid = GuestSpawn.spawnPipes(
                    guestArgv(context, listOf("/bin/bash")).toTypedArray(),
                    guestEnv(context),
                    outFds,
                )
                if (pid <= 0 || outFds[0] < 0 || outFds[1] < 0) return false
                guestPid = pid
                lastExitCode = null
                stdinPfd = ParcelFileDescriptor.adoptFd(outFds[0])
                stdoutPfd = ParcelFileDescriptor.adoptFd(outFds[1])
                writer = FileOutputStream(stdinPfd!!.fileDescriptor)
                    .bufferedWriter(StandardCharsets.UTF_8)
                output.clear()
                sessionAlive = true
                val thread = Thread({
                    try {
                        val reader = BufferedReader(
                            InputStreamReader(
                                FileInputStream(stdoutPfd!!.fileDescriptor),
                                StandardCharsets.UTF_8,
                            )
                        )
                        val buffer = CharArray(8192)
                        var read: Int
                        while (reader.read(buffer).also { read = it } != -1) {
                            synchronized(sessionLock) {
                                output.append(buffer, 0, read)
                                sessionLock.notifyAll()
                            }
                        }
                    } catch (_: Exception) {
                    } finally {
                        synchronized(sessionLock) {
                            sessionAlive = false
                            sessionLock.notifyAll()
                        }
                    }
                }, "guest-session-reader")
                thread.isDaemon = true
                thread.start()
                readerThread = thread
                true
            } catch (_: Exception) {
                stopLocked()
                false
            }
        }
    }

    /**
     * What the session printed before dying, plus the process exit
     * code when known — so a silent proot death leaves a cause in
     * the log instead of just "guest session died" (seen on-device
     * 2026-11-29: the agent session died with no cause at all, and
     * the PTY session exits 255 with no output). Call BEFORE
     * stopLocked(), which destroys the process.
     */
    private fun deathDetails(startLen: Int): String {
        val tail = try {
            output.substring(startLen).trim().takeLast(1500)
        } catch (_: Exception) {
            ""
        }
        // Ask the OS for the exit code (non-blocking waitpid). This
        // reaps the child, so remember the code — a second waitpid
        // would only report "already reaped".
        val code = try {
            lastExitCode?.toString() ?: run {
                if (guestPid <= 0) return@run "?"
                when (val r = GuestSpawn.waitPid(guestPid)) {
                    GuestSpawn.RUNNING -> "?"
                    -1 -> "?"
                    else -> {
                        lastExitCode = r
                        r.toString()
                    }
                }
            }
        } catch (_: Exception) {
            "?"
        }
        return if (tail.isEmpty()) "error: guest session died (exit=$code)"
        else "error: guest session died (exit=$code)\n$tail"
    }

    /**
     * Runs one command in the persistent bash session and returns
     * "exit=<code>\n<output>" (output truncated). A real shell: pipes,
     * redirects and && work; the working directory persists across
     * calls. On timeout sends Ctrl-C, then restarts the session.
     * Never throws.
     */
    fun execute(context: Context, command: String, timeoutSeconds: Long): String {
        val timeout = timeoutSeconds.coerceIn(1L, MAX_TIMEOUT_SECONDS)
        synchronized(sessionLock) {
            interruptRequested = false
            if (!ensureStarted(context)) {
                return "error: Linux guest is not set up yet — open the Terminal tab to set it up."
            }
            val startLen = output.length
            try {
                writer?.write(command)
                writer?.write("\n")
                writer?.write("echo $SENTINEL:$?\n")
                writer?.flush()
            } catch (_: Exception) {
                val details = deathDetails(startLen)
                stopLocked()
                return details
            }
            val deadline = System.currentTimeMillis() + timeout * 1000
            var sentinelAt = -1
            var exitCode = -1
            while (true) {
                val text = output.toString()
                val index = text.indexOf("$SENTINEL:", startLen)
                if (index >= 0) {
                    val lineEnd = text.indexOf('\n', index)
                    val line = if (lineEnd >= 0) {
                        text.substring(index, lineEnd)
                    } else {
                        text.substring(index)
                    }
                    exitCode = line.substringAfter("$SENTINEL:", "-1")
                        .trim().toIntOrNull() ?: -1
                    sentinelAt = index
                    break
                }
                if (interruptRequested) break
                if (!sessionAlive) {
                    val details = deathDetails(startLen)
                    stopLocked()
                    return details
                }
                val remaining = deadline - System.currentTimeMillis()
                if (remaining <= 0) break
                try {
                    sessionLock.wait(remaining.coerceAtMost(1000L))
                } catch (_: InterruptedException) {
                    break
                }
            }
            if (interruptRequested) {
                stopLocked()
                return "error: command cancelled — session restarted"
            }
            if (sentinelAt < 0) {
                try {
                    writer?.write(0x03)
                    writer?.flush()
                } catch (_: Exception) {
                }
                val retryDeadline = System.currentTimeMillis() + 3000
                while (System.currentTimeMillis() < retryDeadline) {
                    val text = output.toString()
                    val index = text.indexOf("$SENTINEL:", startLen)
                    if (index >= 0) {
                        sentinelAt = index
                        val lineEnd = text.indexOf('\n', index)
                        val line = if (lineEnd >= 0) text.substring(index, lineEnd)
                        else text.substring(index)
                        exitCode = line.substringAfter("$SENTINEL:", "-1")
                            .trim().toIntOrNull() ?: -1
                        break
                    }
                    if (!sessionAlive) break
                    try {
                        sessionLock.wait(500L)
                    } catch (_: InterruptedException) {
                        break
                    }
                }
                if (sentinelAt < 0) {
                    // Return what the command printed before the
                    // timeout (tail — the end is where an agent run's
                    // result lives) instead of discarding minutes of
                    // work behind a bare failure line.
                    val partial = output.substring(startLen).trim()
                    val tail = if (partial.length > MAX_OUTPUT_CHARS) {
                        partial.substring(partial.length - MAX_OUTPUT_CHARS)
                    } else {
                        partial
                    }
                    stopLocked()
                    return "error: command timed out after ${timeout}s — session restarted\n$tail"
                }
            }
            val raw = output.substring(startLen, sentinelAt).trim()
            val text = if (raw.length > MAX_OUTPUT_CHARS) {
                raw.substring(0, MAX_OUTPUT_CHARS) + "\n[output truncated]"
            } else {
                raw
            }
            // Drop what was consumed so the buffer does not grow forever.
            val lineEnd = output.indexOf('\n', sentinelAt)
            output.delete(0, if (lineEnd >= 0) lineEnd + 1 else output.length)
            return "exit=$exitCode\n$text"
        }
    }

    fun stop() {
        synchronized(sessionLock) { stopLocked() }
    }

    private fun stopLocked() {
        sessionAlive = false
        // Drop the writer without closing it: the stream is built on
        // stdinPfd's fd, and closing the stream would close the fd a
        // second time (fdsan abort — see GuestPty). The fds are
        // closed exactly once, via their ParcelFileDescriptors below.
        writer = null
        val pid = guestPid
        if (pid > 0) {
            // Graceful stop first, then forceful. Poll waitPid so a
            // child that already exited is reaped, not left a zombie.
            GuestSpawn.killPid(pid, GuestSpawn.SIGTERM)
            var reaped = false
            val deadline = System.currentTimeMillis() + 2000
            while (System.currentTimeMillis() < deadline) {
                when (val r = GuestSpawn.waitPid(pid)) {
                    GuestSpawn.RUNNING -> {
                        try {
                            Thread.sleep(50)
                        } catch (_: InterruptedException) {
                            break
                        }
                    }
                    -1 -> {
                        reaped = true
                        break
                    }
                    else -> {
                        lastExitCode = r
                        reaped = true
                        break
                    }
                }
            }
            if (!reaped) {
                GuestSpawn.killPid(pid, GuestSpawn.SIGKILL)
                when (val r = GuestSpawn.waitPid(pid)) {
                    GuestSpawn.RUNNING, -1 -> Unit
                    else -> lastExitCode = r
                }
            }
        }
        try {
            stdinPfd?.close()
        } catch (_: Exception) {
        }
        try {
            stdoutPfd?.close()
        } catch (_: Exception) {
        }
        stdinPfd = null
        stdoutPfd = null
        guestPid = -1
        readerThread = null
        sessionLock.notifyAll()
    }

    // ── Guest files (resolved on the host, no shell quoting) ─────────

    /**
     * Maps a guest path to the host file behind it, or null when the
     * path escapes the guest. Relative paths live under /home/agent.
     * /phone, /sdcard and /shared map to the bind-mounted host dirs.
     */
    fun resolveGuestPath(context: Context, guestPath: String): File? {
        val absolute = if (guestPath.startsWith("/")) guestPath
        else "$AGENT_HOME/$guestPath"
        val segments = ArrayDeque<String>()
        for (part in absolute.split('/')) {
            when (part) {
                "", "." -> Unit
                ".." -> if (segments.isEmpty()) return null else segments.removeLast()
                else -> segments.addLast(part)
            }
        }
        val first = segments.firstOrNull()
        val rest = segments.drop(1).joinToString("/")
        fun join(base: File, tail: String): File =
            if (tail.isEmpty()) base else File(base, tail)
        val host = when (first) {
            "phone" -> join(sharedDir(context), rest)
            "sdcard" -> {
                val ext = context.getExternalFilesDir(null) ?: return null
                join(ext, rest)
            }
            "shared" -> join(File("/sdcard/PrivateLM"), rest)
            else -> join(guestRoot(context), segments.joinToString("/"))
        }
        val canonical = try {
            host.canonicalFile
        } catch (_: Exception) {
            return null
        }
        val base = when (first) {
            "phone" -> sharedDir(context).canonicalFile
            "sdcard" -> context.getExternalFilesDir(null)?.canonicalFile ?: return null
            "shared" -> File("/sdcard/PrivateLM").canonicalFile
            else -> guestRoot(context).canonicalFile
        }
        if (canonical != base && !canonical.path.startsWith(base.path + "/")) return null
        return canonical
    }

    fun writeFile(context: Context, guestPath: String, content: String): String {
        val bytes = content.toByteArray(StandardCharsets.UTF_8)
        if (bytes.size > MAX_WRITE_BYTES) {
            return "guestWrite failed: content is over 100 KB in one call"
        }
        val file = resolveGuestPath(context, guestPath)
            ?: return "guestWrite failed: path escapes the guest ($guestPath)"
        return try {
            file.parentFile?.mkdirs()
            file.writeBytes(bytes)
            "wrote ${bytes.size} bytes to $guestPath"
        } catch (e: Exception) {
            "guestWrite failed: ${e.message ?: e.toString()}"
        }
    }

    fun writeFileBytes(context: Context, guestPath: String, bytes: ByteArray): String {
        if (bytes.size > MAX_WRITE_BYTES) {
            return "guestWriteDocx failed: content is over 100 KB in one call"
        }
        val file = resolveGuestPath(context, guestPath)
            ?: return "guestWriteDocx failed: path escapes the guest ($guestPath)"
        return try {
            file.parentFile?.mkdirs()
            file.writeBytes(bytes)
            "wrote ${bytes.size} bytes to $guestPath"
        } catch (e: Exception) {
            "guestWriteDocx failed: ${e.message ?: e.toString()}"
        }
    }

    fun readFile(context: Context, guestPath: String): String {
        val file = resolveGuestPath(context, guestPath)
            ?: return "guestRead failed: path escapes the guest ($guestPath)"
        if (!file.isFile) return "guestRead failed: not found ($guestPath)"
        return try {
            val text = file.readText(StandardCharsets.UTF_8)
            if (text.length > MAX_OUTPUT_CHARS) {
                text.substring(0, MAX_OUTPUT_CHARS) + "\n[output truncated]"
            } else {
                text
            }
        } catch (e: Exception) {
            "guestRead failed: ${e.message ?: e.toString()}"
        }
    }

    /**
     * Raw bytes of a guest file, or null when the path escapes the
     * guest, the file is missing/unreadable, or it is over the
     * 100 KB one-call cap (same cap as [writeFileBytes]). Text reads
     * go through [readFile]; this is for binary files the Dart side
     * decodes itself — a .docx is a ZIP, and decoding its bytes as
     * UTF-8 text (what [readFile] does) hands the model binary
     * garbage it cannot use.
     */
    fun readFileBytes(context: Context, guestPath: String): ByteArray? {
        val file = resolveGuestPath(context, guestPath) ?: return null
        if (!file.isFile) return null
        return try {
            if (file.length() > MAX_WRITE_BYTES) return null
            file.readBytes()
        } catch (_: Exception) {
            null
        }
    }

    fun listDir(context: Context, guestPath: String): String {
        val dir = resolveGuestPath(context, guestPath)
            ?: return "guestList failed: path escapes the guest ($guestPath)"
        if (!dir.isDirectory) return "guestList failed: not a directory ($guestPath)"
        return try {
            val entries = dir.listFiles()?.sortedWith(
                compareBy({ !it.isDirectory }, { it.name.lowercase() })
            ) ?: emptyList()
            if (entries.isEmpty()) return "$guestPath is empty"
            val out = StringBuilder("$guestPath:\n")
            for (entry in entries.take(200)) {
                if (entry.isDirectory) {
                    out.append(entry.name).append("/\n")
                } else {
                    out.append(entry.name).append(" (${entry.length()} bytes)\n")
                }
            }
            if (entries.size > 200) out.append("... and ${entries.size - 200} more")
            out.toString().trim()
        } catch (e: Exception) {
            "guestList failed: ${e.message ?: e.toString()}"
        }
    }
}
