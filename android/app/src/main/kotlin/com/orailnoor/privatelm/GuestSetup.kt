package com.orailnoor.privatelm

import android.content.Context
import android.system.Os
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.zip.GZIPInputStream

/**
 * First-run setup of the Ubuntu guest: copies the bundled rootfs
 * tarball out of the APK assets, verifies its sha256, extracts it
 * to filesDir/linux-guest, then installs python3/git/nodejs once
 * over the network. Without network the guest still boots with the
 * base tools and the packages install is retried later.
 *
 * State is kept here for polling; the Dart side persists the final
 * state in Hive so setup never re-runs.
 */
object GuestSetup {
    const val TARBALL_ASSET = "ubuntu-base-22.04-base-arm64.tar.gz"
    const val TARBALL_SHA256 =
        "6dd67ec02fdc64b5bba4125066462d01e66a2ae14c4c9e571541fba617d7e721"
    const val TARBALL_SIZE = 27660560L
    private const val MIN_FREE_BYTES = 400L * 1024 * 1024
    private const val APT_PACKAGES =
        "python3 git nodejs openssh-client bash curl"

    @Volatile var state = "not_started"
        private set
    @Volatile var progress = 0f
        private set
    @Volatile var message = ""
        private set
    @Volatile private var running = false

    fun status(context: Context): Map<String, Any> = mapOf(
        "state" to state,
        "progress" to progress.toDouble(),
        "message" to message,
        "guestReady" to (state == "ready" || state == "ready_no_packages"),
        "packagesInstalled" to GuestSession.packagesInstalled(context),
    )

    fun start(context: Context) {
        synchronized(this) {
            if (running) return
            if (state == "ready" || state == "ready_no_packages") return
            running = true
        }
        Thread({ runSetup(context.applicationContext) }, "guest-setup").start()
    }

    /** Re-runs only the package install when the rootfs is ready. */
    fun retryPackages(context: Context) {
        synchronized(this) {
            if (running) return
            if (state != "ready_no_packages" && state != "failed") return
            if (!GuestSession.isInstalled(context)) return
            running = true
        }
        Thread({
            try {
                installPackages(context.applicationContext)
            } finally {
                synchronized(this) { running = false }
            }
        }, "guest-setup-retry").start()
    }

    private fun runSetup(context: Context) {
        try {
            state = "copying"
            progress = 0.02f
            message = "Checking storage…"
            if (GuestSession.freeBytes(context) < MIN_FREE_BYTES) {
                fail("Not enough free space — the Linux guest needs 400 MB free.")
                return
            }
            val tarball = File(context.filesDir, "linux-guest.tar.gz")
            if (!tarball.isFile || tarball.length() != TARBALL_SIZE ||
                sha256(tarball) != TARBALL_SHA256
            ) {
                message = "Copying the Linux system…"
                copyAsset(context, tarball)
                if (sha256(tarball) != TARBALL_SHA256) {
                    tarball.delete()
                    fail("The Linux system file failed its integrity check.")
                    return
                }
            }
            state = "extracting"
            progress = 0.2f
            message = "Extracting the Linux system…"
            val staging = File(context.filesDir, "linux-guest.new")
            staging.deleteRecursively()
            staging.mkdirs()
            extractTarball(tarball, staging) { fraction ->
                progress = 0.2f + 0.6f * fraction
            }
            val root = GuestSession.guestRoot(context)
            root.deleteRecursively()
            if (!staging.renameTo(root)) {
                fail("Could not activate the Linux system.")
                return
            }
            File(root, "home/agent").mkdirs()
            File(root, "phone").mkdirs()
            File(root, "sdcard").mkdirs()
            File(root, "shared").mkdirs()
            tarball.delete()
            installPackages(context)
        } catch (e: Exception) {
            fail(e.message ?: e.toString())
        } finally {
            synchronized(this) { running = false }
        }
    }

    private fun installPackages(context: Context) {
        state = "installing"
        progress = 0.85f
        message = "Installing python3, git and nodejs…"
        val update = GuestSession.execute(
            context, "apt-get update", 120
        )
        if (!update.startsWith("exit=0")) {
            GuestSession.execute(context, "echo setup > /dev/null", 10)
            state = "ready_no_packages"
            progress = 1f
            message = "Linux guest is ready, but the extra packages need " +
                "network — retry from the Terminal tab when online."
            File(GuestSession.guestRoot(context), GuestSession.READY_MARKER)
                .writeText("ready_no_packages\n")
            return
        }
        val install = GuestSession.execute(
            context, "DEBIAN_FRONTEND=noninteractive apt-get install -y $APT_PACKAGES", 300
        )
        if (!install.startsWith("exit=0")) {
            state = "ready_no_packages"
            progress = 1f
            message = "Linux guest is ready, but installing $APT_PACKAGES failed — retry from the Terminal tab."
            File(GuestSession.guestRoot(context), GuestSession.READY_MARKER)
                .writeText("ready_no_packages\n")
            return
        }
        File(GuestSession.guestRoot(context), GuestSession.PACKAGES_MARKER)
            .writeText("installed\n")
        File(GuestSession.guestRoot(context), GuestSession.READY_MARKER)
            .writeText("ready\n")
        state = "ready"
        progress = 1f
        message = "Linux guest is ready."
    }

    private fun fail(text: String) {
        state = "failed"
        progress = 0f
        message = text
    }

    private fun copyAsset(context: Context, dest: File) {
        context.assets.open(TARBALL_ASSET).use { input ->
            FileOutputStream(dest).use { output ->
                val buffer = ByteArray(1024 * 1024)
                var read: Int
                while (input.read(buffer).also { read = it } != -1) {
                    output.write(buffer, 0, read)
                }
            }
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
     * skipped. File modes come from the tar header.
     */
    private fun extractTarball(
        tarball: File,
        destDir: File,
        onProgress: (Float) -> Unit,
    ) {
        val total = tarball.length().coerceAtLeast(1L)
        var compressedRead = 0L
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
                        }
                    }
                    '2' -> {
                        val target = safeTarget(destDir, name)
                        val link = readName(header, 157, 100)
                        if (target != null) {
                            target.parentFile?.mkdirs()
                            runCatching { target.delete() }
                            runCatching { Os.symlink(link, target.path) }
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
                        }
                    }
                    else -> skipBlocks(gzip, dataBlocks)
                }
                onProgress((compressedRead.toFloat() / total).coerceIn(0f, 1f))
            }
        }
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
