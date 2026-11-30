package com.orailnoor.privatelm

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import io.flutter.plugin.common.EventChannel
import java.io.FileInputStream
import java.io.FileOutputStream

/**
 * The terminal tab's PTY session: a proot bash with a real
 * pseudoterminal, through the vendored Termux JNI
 * (cpp/termux_pty.c, GPL-3.0). Output flows as raw bytes on the
 * guestPtyStream EventChannel; the Dart side decodes UTF-8
 * incrementally and feeds xterm2.
 *
 * Separate from [GuestSession] (the agent's pipe session) on
 * purpose: one session per user of the guest, so the model's
 * commands never interleave with the user's typing.
 */
object GuestPty {
    init {
        System.loadLibrary("termux")
    }

    private external fun createSubprocess(
        cmd: String,
        cwd: String,
        args: Array<String>,
        envVars: Array<String>,
        processId: IntArray,
        rows: Int,
        columns: Int,
        cellWidth: Int,
        cellHeight: Int,
    ): Int

    private external fun setPtyWindowSize(
        fd: Int,
        rows: Int,
        cols: Int,
        cellWidth: Int,
        cellHeight: Int,
    )

    private external fun setPtyUTF8Mode(fd: Int)
    private external fun waitFor(pid: Int): Int

    @Volatile private var fd = -1
    @Volatile private var pid = -1
    @Volatile private var running = false
    private var pfd: ParcelFileDescriptor? = null
    private var output: FileOutputStream? = null
    private var eventSink: EventChannel.EventSink? = null
    private var readerThread: Thread? = null
    private var waiterThread: Thread? = null

    /**
     * Flutter's EventSink MUST be called on the main thread
     * (FlutterJNI enforces @UiThread and throws otherwise). The
     * reader and waiter threads below are background threads, so
     * every event goes through this handler. Calling the sink
     * directly from those threads crashed the whole app on
     * 2026-11-29 (dropbox: "Methods marked with @UiThread must
     * be executed on the main thread. Current thread:
     * guest-pty-waiter", GuestPty.kt:122).
     */
    private val mainHandler = Handler(Looper.getMainLooper())

    fun setEventSink(sink: EventChannel.EventSink?) {
        eventSink = sink
    }

    /** Starts the PTY bash. Returns an error string, or null on success. */
    @Synchronized
    fun start(context: Context, rows: Int, cols: Int): String? {
        if (running) return null
        if (!GuestSession.isInstalled(context)) {
            return "Linux guest is not set up yet — set it up first."
        }
        val argv = GuestSession.guestArgv(context, listOf("/bin/bash"))
        val env = GuestSession.guestEnv(context)
        // Already-installed guests never re-run setup: make sure DNS
        // is in place before launch (idempotent — see ensureGuestDns).
        val dns = GuestSession.ensureGuestDns(context)
        // The ELF loader link lives on the host filesystem: once it is
        // missing or dangling, proot cannot even start bash to repair
        // it from inside. The agent's pipe session already calls this;
        // the terminal tab must self-heal too (seen on-device
        // 2026-11-30: execve("/usr/bin/bash"): No such file or
        // directory because the interpreter was gone).
        GuestSession.ensureGuestLoader(context)
        GuestSession.ensureSudoShim(context)
        val pidArray = IntArray(1)
        return try {
            val masterFd = createSubprocess(
                argv[0], GuestSession.AGENT_HOME,
                argv.toTypedArray(), env, pidArray,
                rows.coerceIn(1, 200), cols.coerceIn(1, 500), 8, 16
            )
            if (masterFd < 0) return "Could not open the terminal."
            fd = masterFd
            pid = pidArray[0]
            pfd = ParcelFileDescriptor.adoptFd(masterFd)
            output = FileOutputStream(pfd!!.fileDescriptor)
            setPtyUTF8Mode(masterFd)
            running = true
            startReader()
            startWaiter()
            // Diagnostics for the next on-device test: what exactly
            // was launched (argv + env keys) goes to the app log
            // (Settings → Logs) as a 'log' event, so a silent 255
            // exit can be matched against the real command. Env
            // values are keys only, except the loader and tmp paths,
            // which hold no secrets. The waiter's exit code is logged
            // on the Dart side already ('Terminal session exited: N').
            val sink = eventSink
            if (sink != null) {
                val argvText = argv.joinToString(" ")
                val envSummary = env.joinToString(", ") { entry ->
                    val key = entry.substringBefore('=')
                    if (key == "PROOT_LOADER" || key == "PROOT_TMP_DIR") {
                        entry
                    } else {
                        key
                    }
                }
                val line = "PTY start: $argvText | env: $envSummary | dns: $dns"
                mainHandler.post { sink.success(mapOf("log" to line)) }
            }
            null
        } catch (e: Exception) {
            stopLocked()
            e.message ?: e.toString()
        }
    }

    private fun startReader() {
        val input = FileInputStream(pfd!!.fileDescriptor)
        val thread = Thread({
            try {
                val buffer = ByteArray(8192)
                var read: Int
                while (input.read(buffer).also { read = it } != -1) {
                    val data = buffer.copyOf(read)
                    val sink = eventSink
                    if (sink != null) {
                        mainHandler.post { sink.success(data) }
                    }
                }
            } catch (_: Exception) {
            }
        }, "guest-pty-reader")
        thread.isDaemon = true
        thread.start()
        readerThread = thread
    }

    private fun startWaiter() {
        val watchedPid = pid
        val thread = Thread({
            val code = try {
                waitFor(watchedPid)
            } catch (_: Exception) {
                -1
            }
            synchronized(this) {
                if (running) {
                    running = false
                    val sink = eventSink
                    if (sink != null) {
                        mainHandler.post {
                            sink.success(mapOf("exit" to code))
                            sink.endOfStream()
                        }
                    }
                    stopLocked()
                }
            }
        }, "guest-pty-waiter")
        thread.isDaemon = true
        thread.start()
        waiterThread = thread
    }

    fun write(bytes: ByteArray) {
        try {
            output?.write(bytes)
            output?.flush()
        } catch (_: Exception) {
        }
    }

    fun resize(rows: Int, cols: Int) {
        val currentFd = fd
        if (currentFd < 0) return
        try {
            setPtyWindowSize(
                currentFd, rows.coerceIn(1, 200), cols.coerceIn(1, 500), 8, 16
            )
        } catch (_: Exception) {
        }
    }

    @Synchronized
    fun stop() {
        stopLocked()
    }

    private fun stopLocked() {
        running = false
        // The PTY master fd is OWNED by the ParcelFileDescriptor
        // (adoptFd). Closing it any other way — the raw JNI close(fd),
        // or the FileOutputStream built on it — trips Android's fdsan
        // and aborts the whole process with SIGABRT (2026-11-29
        // tombstone: "attempted to close file descriptor 213,
        // expected to be unowned, actually owned by
        // ParcelFileDescriptor", in stopLocked called from the waiter).
        // So close ONLY the ParcelFileDescriptor, exactly once. The
        // output stream and the reader's input stream share this fd;
        // after the close their reads/writes fail silently and the
        // reader thread exits on its own.
        output = null
        try {
            pfd?.close()
        } catch (_: Exception) {
        }
        pfd = null
        fd = -1
        pid = -1
        readerThread = null
        waiterThread = null
    }

    fun isRunning(): Boolean = running
}
