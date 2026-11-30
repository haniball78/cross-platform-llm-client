package com.orailnoor.privatelm

import android.content.Context
import android.system.Os
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.zip.GZIPInputStream

/**
 * First-run setup of the Ubuntu guest: downloads the stock rootfs
 * tarball from the official Ubuntu server (it is NOT bundled in the
 * APK), verifies its sha256, extracts it to filesDir/linux-guest,
 * then installs python3/git/nodejs once over the network. Without
 * network the setup fails cleanly and can be retried later; the app
 * works without the guest until then.
 *
 * State is kept here for polling; the Dart side persists the final
 * state in Hive so setup never re-runs.
 */
object GuestSetup {
    const val TARBALL_URL =
        "https://cdimage.ubuntu.com/ubuntu-base/releases/22.04/release/ubuntu-base-22.04-base-arm64.tar.gz"
    const val TARBALL_SHA256 =
        "6dd67ec02fdc64b5bba4125066462d01e66a2ae14c4c9e571541fba617d7e721"
    const val TARBALL_SIZE = 27660560L
    private const val MIN_FREE_BYTES = 400L * 1024 * 1024
    private const val APT_PACKAGES =
        "python3 git nodejs openssh-client bash curl"
    private const val MAX_LOG_LINES = 200

    @Volatile var state = "not_started"
        private set
    @Volatile var progress = 0f
        private set
    @Volatile var message = ""
        private set
    @Volatile private var running = false

    /** Timestamped setup log: kept in memory (capped) and exposed via
     * status() so the Dart side forwards it to the app log — the one
     * place logs live (Settings → Logs). There is no second log file
     * and no separate log screen: a failed setup must be diagnosable
     * from the app log alone. */
    private val logLines = mutableListOf<String>()

    private fun log(context: Context, line: String) {
        val stamp = SimpleDateFormat("HH:mm:ss", Locale.US).format(Date())
        val entry = "[$stamp] $line"
        synchronized(logLines) {
            logLines.add(entry)
            if (logLines.size > MAX_LOG_LINES) logLines.removeAt(0)
        }
    }

    private fun logSnapshot(): String = synchronized(logLines) {
        logLines.joinToString("\n")
    }.takeLast(8000)

    fun status(context: Context): Map<String, Any> {
        val effective = effectiveState(context)
        return mapOf(
            "state" to effective,
            "progress" to progress.toDouble(),
            "message" to message,
            "log" to logSnapshot(),
            "guestReady" to (effective == "ready" || effective == "ready_no_packages"),
            "packagesInstalled" to GuestSession.packagesInstalled(context),
        )
    }

    /**
     * The state the marker file implies when no setup is running.
     * The in-memory [state] resets to "not_started" on every process
     * restart, but the marker file survives — so after a restart (or
     * a setup interrupted mid-run, seen on-device 2026-11-29: the app
     * restarted during the extract and the Terminal tab sat on
     * "Extracting the system…" forever with no setup running and no
     * Retry button), the marker is the truth. A guest whose rootfs is
     * extracted counts as ready_no_packages even when the marker
     * still says "installing": the packages step is the only thing
     * left, and the terminal must not wait for it.
     */
    private fun derivedState(context: Context): String {
        val root = GuestSession.guestRoot(context)
        val marker = try {
            File(root, GuestSession.READY_MARKER).takeIf { it.isFile }
                ?.readText()?.trim()
        } catch (_: Exception) {
            null
        } ?: return "not_started"
        return when (marker) {
            "ready" -> "ready"
            "ready_no_packages" -> "ready_no_packages"
            "installing" ->
                if (File(root, "bin/bash").isFile) "ready_no_packages"
                else "not_started"
            else -> "not_started"
        }
    }

    /** The in-memory state, or the marker-derived one when no setup
     * has run yet in this process. */
    private fun effectiveState(context: Context): String =
        if (state == "not_started") derivedState(context) else state

    fun start(context: Context) {
        synchronized(this) {
            if (running) return
            val effective = effectiveState(context)
            if (effective == "ready" || effective == "ready_no_packages") return
            running = true
        }
        Thread({ runSetup(context.applicationContext) }, "guest-setup").start()
    }

    /** Re-runs only the package install when the rootfs is ready. */
    fun retryPackages(context: Context) {
        synchronized(this) {
            if (running) return
            val effective = effectiveState(context)
            if (effective != "ready_no_packages" && effective != "failed") return
            if (!GuestSession.isInstalled(context)) return
            running = true
        }
        Thread({
            try {
                log(context.applicationContext, "Retrying package install…")
                installPackages(context.applicationContext)
            } finally {
                synchronized(this) { running = false }
            }
        }, "guest-setup-retry").start()
    }

    private fun runSetup(context: Context) {
        try {
            synchronized(logLines) { logLines.clear() }
            val freeMb = GuestSession.freeBytes(context) / (1024 * 1024)
            log(context, "Setup started — free space: $freeMb MB (need 400 MB)")
            progress = 0.02f
            message = "Checking storage…"
            if (GuestSession.freeBytes(context) < MIN_FREE_BYTES) {
                fail(context, "Not enough free space — the Linux guest needs 400 MB free.")
                return
            }
            val root = GuestSession.guestRoot(context)
            // Resumable setup: when the rootfs is already extracted
            // (an earlier run got interrupted after the extract —
            // seen on-device 2026-11-29, marker "installing" with a
            // complete guest), do NOT wipe it and re-download: jump
            // straight to the package install. Re-extracting a
            // working guest wastes the download and, worse, leaves
            // the tab stuck on "Extracting…" if the run is
            // interrupted again.
            val alreadyExtracted = File(root, "bin/bash").isFile &&
                File(root, GuestSession.READY_MARKER).isFile
            val tarball = File(context.filesDir, "linux-guest.tar.gz")
            if (!alreadyExtracted) {
                if (!tarball.isFile || tarball.length() != TARBALL_SIZE ||
                    sha256(tarball) != TARBALL_SHA256
                ) {
                    state = "downloading"
                    message = "Downloading the Linux system (28 MB)…"
                    tarball.delete()
                    log(context, "Downloading tarball from $TARBALL_URL")
                    try {
                        downloadTarball(tarball)
                    } catch (e: Exception) {
                        tarball.delete()
                        fail(context, "Could not download the Linux system: " +
                            "${e.message} — check the network and retry.")
                        return
                    }
                    log(context, "Downloaded ${tarball.length()} bytes")
                    if (sha256(tarball) != TARBALL_SHA256) {
                        tarball.delete()
                        fail(context, "The Linux system file failed its integrity check.")
                        return
                    }
                    log(context, "SHA-256 verified")
                } else {
                    log(context, "Tarball already on disk, hash OK — skipping download")
                }
                state = "extracting"
                progress = 0.2f
                message = "Extracting the Linux system…"
                val staging = File(context.filesDir, "linux-guest.new")
                staging.deleteRecursively()
                staging.mkdirs()
                log(context, "Extracting tarball…")
                val extracted = extractTarball(tarball, staging) { fraction ->
                    progress = 0.2f + 0.6f * fraction
                }
                log(context, "Extracted $extracted entries")
                root.deleteRecursively()
                if (!staging.renameTo(root)) {
                    fail(context, "Could not activate the Linux system.")
                    return
                }
                log(context, "Activated linux-guest")
            } else {
                log(context, "Guest already extracted — resuming at package install")
            }
            File(root, "home/agent").mkdirs()
            File(root, "phone").mkdirs()
            File(root, "sdcard").mkdirs()
            File(root, "shared").mkdirs()
            log(context, "Guest DNS: ${GuestSession.ensureGuestDns(context)}")
            // The ready marker must exist BEFORE installPackages runs:
            // the agent session (GuestSession.execute) refuses to start
            // until isInstalled() is true, and isInstalled() checks this
            // marker. Without it the first-run apt step always fails
            // with "Linux guest is not set up yet" (seen on-device
            // 2026-11-29: setup logged exactly that error and the
            // packages were never installed). installPackages
            // overwrites the marker with ready / ready_no_packages.
            File(root, GuestSession.READY_MARKER).writeText("installing\n")
            tarball.delete()
            installPackages(context)
        } catch (e: Exception) {
            log(context, "FAILED with exception: ${e.message ?: e.toString()}")
            e.stackTraceToString().lineSequence().take(10).forEach {
                log(context, it)
            }
            fail(context, e.message ?: e.toString())
        } finally {
            synchronized(this) { running = false }
        }
    }

    private fun installPackages(context: Context) {
        state = "installing"
        progress = 0.85f
        message = "Installing python3, git and nodejs…"
        log(context, "Installing packages — apt-get update…")
        val update = GuestSession.execute(
            context, "apt-get update", 120
        )
        if (!update.startsWith("exit=0")) {
            log(context, "apt-get update failed: ${update.lineSequence().firstOrNull()}")
            log(context, update.takeLast(800))
            GuestSession.execute(context, "echo setup > /dev/null", 10)
            state = "ready_no_packages"
            progress = 1f
            message = "Linux guest is ready, but the extra packages need " +
                "network — retry from the Terminal tab when online."
            File(GuestSession.guestRoot(context), GuestSession.READY_MARKER)
                .writeText("ready_no_packages\n")
            return
        }
        log(context, "apt-get update OK — preparing $APT_PACKAGES…")
        // Android's FUSE data partition denies link(2). dpkg needs a
        // hardlink backup before upgrading any already installed
        // package, so "apt-get install" always dies with
        // "unable to make backup link ... Permission denied" — and
        // even a plain dpkg run fails to create status-old. Pin apt
        // to the jammy release so ONLY new packages are selected,
        // drop stale archives from an earlier failed attempt, then
        // download without invoking dpkg at all.
        val prepare = GuestSession.execute(
            context,
            "rm -f /var/lib/dpkg/updates/* /var/cache/apt/archives/*.deb; " +
                "printf 'Package: *\\nPin: release a=jammy\\nPin-Priority: 1001\\n' " +
                "> /etc/apt/preferences",
            30
        )
        if (!prepare.startsWith("exit=0")) {
            log(context, "apt prepare failed: ${prepare.lineSequence().firstOrNull()}")
            noPackages(context, "prepare")
            return
        }
        val download = GuestSession.execute(
            context,
            "DEBIAN_FRONTEND=noninteractive apt-get install --download-only -y $APT_PACKAGES",
            300
        )
        if (!download.startsWith("exit=0")) {
            log(context, "apt download failed: ${download.lineSequence().firstOrNull()}")
            log(context, download.takeLast(800))
            noPackages(context, "download")
            return
        }
        // dpkg-deb -x needs no link(2) and no dpkg status writes,
        // but some debs (libexpat1) ship a /lib/aarch64-linux-gnu
        // tree that REPLACES the directory holding the loader
        // symlink — after that even bash cannot start. Extract into
        // a staging dir and copy with --no-preserve=links so the
        // live /lib tree is never deleted. A single optional deb
        // (perl) can still fail on Android's link() ban; skip it and
        // verify the packages we actually need instead.
        log(context, "Unpacking $APT_PACKAGES without dpkg…")
        val unpack = GuestSession.execute(
            context,
            "rm -rf /tmp/deb-stage; mkdir -p /tmp/deb-stage; " +
                "for f in /var/cache/apt/archives/*.deb; do " +
                "rm -rf /tmp/deb-stage; mkdir -p /tmp/deb-stage; " +
                "dpkg-deb -x \"\$f\" /tmp/deb-stage 2>/dev/null || echo skip \"\$f\"; " +
                "cp -a --no-preserve=links /tmp/deb-stage/. / 2>/dev/null || " +
                "echo copy-failed \"\$f\"; done; " +
                "ldconfig 2>/dev/null; " +
                "python3 --version && git --version && node --version",
            300
        )
        if (!unpack.startsWith("exit=0")) {
            log(context, "unpack failed: ${unpack.lineSequence().firstOrNull()}")
            log(context, unpack.takeLast(800))
            noPackages(context, "unpack")
            return
        }
        File(GuestSession.guestRoot(context), GuestSession.PACKAGES_MARKER)
            .writeText("installed\n")
        File(GuestSession.guestRoot(context), GuestSession.READY_MARKER)
            .writeText("ready\n")
        state = "ready"
        progress = 1f
        message = "Linux guest is ready."
        log(context, "Setup ready — packages installed")
    }

    private fun noPackages(context: Context, stage: String) {
        state = "ready_no_packages"
        progress = 1f
        message = "Linux guest is ready, but $stage of $APT_PACKAGES failed — retry from the Terminal tab."
        File(GuestSession.guestRoot(context), GuestSession.READY_MARKER)
            .writeText("ready_no_packages\n")
    }

    private fun fail(context: Context, text: String) {
        state = "failed"
        progress = 0f
        message = text
        log(context, "FAILED: $text")
    }

    /**
     * Downloads the rootfs tarball from the official Ubuntu server.
     * Progress runs 0.02–0.20 of the whole setup. A partial or
     * size-mismatched download throws; the caller deletes the file.
     */
    private fun downloadTarball(dest: File) {
        val conn = URL(TARBALL_URL).openConnection() as HttpURLConnection
        conn.instanceFollowRedirects = true
        conn.connectTimeout = 15_000
        conn.readTimeout = 30_000
        conn.connect()
        if (conn.responseCode != HttpURLConnection.HTTP_OK) {
            throw IOException("HTTP ${conn.responseCode}")
        }
        val total = conn.contentLengthLong
        if (total > 0 && total != TARBALL_SIZE) {
            throw IOException("unexpected size: $total bytes")
        }
        conn.inputStream.use { input ->
            FileOutputStream(dest).use { output ->
                val buffer = ByteArray(1024 * 1024)
                var read: Int
                var downloaded = 0L
                while (input.read(buffer).also { read = it } != -1) {
                    output.write(buffer, 0, read)
                    downloaded += read
                    if (total > 0) {
                        progress = 0.02f + 0.18f * (downloaded.toFloat() / total)
                    }
                }
            }
        }
        if (dest.length() != TARBALL_SIZE) {
            throw IOException("incomplete download: ${dest.length()} bytes")
        }
    }

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        FileInputStream(file).use { input ->
            val buffer = ByteArray(1024 * 1024)
            var read: Int
            while (input.read(buffer).also { read = it } != -1) {
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    /**
     * Streaming GNU tar reader: regular files, dirs, symlinks and
     * hardlinks; GNU longnames; device nodes and anything else are
     * skipped. File modes come from the tar header. Returns the
     * number of entries written, for the setup log.
     */
    private fun extractTarball(
        tarball: File,
        destDir: File,
        onProgress: (Float) -> Unit,
    ): Int {
        val total = tarball.length().coerceAtLeast(1L)
        var compressedRead = 0L
        var extracted = 0
        val counting = object : FileInputStream(tarball) {
            override fun read(b: ByteArray, off: Int, len: Int): Int {
                val n = super.read(b, off, len)
                if (n > 0) compressedRead += n
                return n
            }
            override fun read(): Int {
                val n = super.read()
                if (n >= 0) compressedRead += 1
                return n
            }
        }
        GZIPInputStream(BufferedInputStream(counting, 1024 * 1024)).use { gzip ->
            val header = ByteArray(512)
            var pendingLongName: String? = null
            while (true) {
                if (!readFully(gzip, header)) break
                if (header.all { it == 0.toByte() }) break
                val size = parseOctal(header, 124, 12)
                val typeflag = header[156].toInt().toChar()
                var name = pendingLongName ?: readName(header)
                pendingLongName = null
                val dataBlocks = ((size + 511) / 512).toInt()
                when (typeflag) {
                    'L' -> {
                        val nameBytes = ByteArray(size.toInt())
                        readFully(gzip, nameBytes)
                        pendingLongName = String(
                            nameBytes, 0,
                            nameBytes.indexOf(0).takeIf { it >= 0 } ?: nameBytes.size,
                            Charsets.UTF_8
                        )
                    }
                    'x', 'g' -> skipBlocks(gzip, dataBlocks)
                    '5' -> {
                        val dir = safeTarget(destDir, name)
                        if (dir != null) {
                            dir.mkdirs()
                            runCatching {
                                Os.chmod(dir.path, parseOctal(header, 100, 8))
                            }
                            extracted++
                        }
                    }
                    '2' -> {
                        val target = safeTarget(destDir, name)
                        val link = readName(header, 157, 100)
                        if (target != null) {
                            target.parentFile?.mkdirs()
                            runCatching { target.delete() }
                            runCatching { Os.symlink(link, target.path) }
                            extracted++
                        }
                    }
                    '1' -> {
                        val target = safeTarget(destDir, name)
                        val link = readName(header, 157, 100)
                        if (target != null) {
                            target.parentFile?.mkdirs()
                            val source = safeTarget(destDir, link)
                            if (source != null && source.isFile) {
                                source.copyTo(target, overwrite = true)
                                extracted++
                            }
                        }
                        skipBlocks(gzip, dataBlocks)
                    }
                    '0', '\u0000' -> {
                        val target = safeTarget(destDir, name)
                        if (target == null) {
                            skipBlocks(gzip, dataBlocks)
                        } else {
                            target.parentFile?.mkdirs()
                            FileOutputStream(target).use { out ->
                                var remaining = size
                                val buffer = ByteArray(64 * 1024)
                                while (remaining > 0) {
                                    val want = minOf(buffer.size, remaining)
                                    val read = gzip.read(buffer, 0, want)
                                    if (read < 0) break
                                    out.write(buffer, 0, read)
                                    remaining -= read
                                }
                            }
                            skipBytes(gzip, dataBlocks * 512L - size)
                            runCatching {
                                Os.chmod(target.path, parseOctal(header, 100, 8))
                            }
                            extracted++
                        }
                    }
                    else -> skipBlocks(gzip, dataBlocks)
                }
                onProgress((compressedRead.toFloat() / total).coerceIn(0f, 1f))
            }
        }
        return extracted
    }

    private fun readFully(input: java.io.InputStream, buffer: ByteArray): Boolean {
        var offset = 0
        while (offset < buffer.size) {
            val read = input.read(buffer, offset, buffer.size - offset)
            if (read < 0) return offset > 0
            offset += read
        }
        return true
    }

    private fun skipBlocks(input: java.io.InputStream, blocks: Int) {
        skipBytes(input, blocks * 512L)
    }

    private fun skipBytes(input: java.io.InputStream, bytes: Long) {
        if (bytes <= 0) return
        var remaining = bytes
        val buffer = ByteArray(64 * 1024)
        while (remaining > 0) {
            val read = input.read(buffer, 0, minOf(buffer.size.toLong(), remaining).toInt())
            if (read < 0) return
            remaining -= read
        }
    }

    private fun readName(header: ByteArray, offset: Int = 0, length: Int = 100): String {
        var end = offset
        while (end < offset + length && header[end] != 0.toByte()) end++
        var name = String(header, offset, end - offset, Charsets.UTF_8)
        // ustar prefix field.
        if (offset == 0) {
            var prefixEnd = 345
            while (prefixEnd < 500 && header[prefixEnd] != 0.toByte()) prefixEnd++
            if (prefixEnd > 345) {
                val prefix = String(header, 345, prefixEnd - 345, Charsets.UTF_8)
                if (prefix.isNotEmpty()) name = "$prefix/$name"
            }
        }
        return name
    }

    private fun parseOctal(header: ByteArray, offset: Int, length: Int): Int {
        var end = offset
        while (end < offset + length &&
            (header[end] == 0.toByte() || header[end] == ' '.code.toByte())
        ) end++
        var value = 0
        while (end < offset + length) {
            val c = header[end].toInt() - '0'.code
            if (c < 0 || c > 7) break
            value = value * 8 + c
            end++
        }
        return value
    }

    /** Resolves a tar entry under [destDir], or null when it escapes. */
    private fun safeTarget(destDir: File, name: String): File? {
        var clean = name.trimStart('/')
        while (clean.startsWith("./")) clean = clean.substring(2)
        val parts = clean.split('/').filter { it.isNotEmpty() && it != "." }
        if (parts.any { it == ".." }) return null
        if (parts.isEmpty()) return null
        val base = destDir.canonicalFile
        val target = File(base, parts.joinToString("/")).canonicalFile
        if (target != base && !target.path.startsWith(base.path + "/")) return null
        return target
    }
}
