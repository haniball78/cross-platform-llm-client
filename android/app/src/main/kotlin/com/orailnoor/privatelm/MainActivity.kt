package com.orailnoor.privatelm

import android.app.AlertDialog
import android.app.AlarmManager
import android.app.DownloadManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.speech.tts.TextToSpeech
import java.util.Locale
import androidx.core.content.FileProvider
import android.util.Log
import android.os.Handler
import android.os.Looper
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread
import kotlin.system.exitProcess
import java.util.concurrent.ConcurrentHashMap
import org.json.JSONObject

class MainActivity : FlutterActivity() {
    private val importChannelName = "com.aichat.ai_chat/model_import"
    private val importRequestCode = 4207
    private val folderRequestCode = 4208
    private var pendingFolderResult: MethodChannel.Result? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    private var importChannel: MethodChannel? = null
    private val overlayChannelName = "com.orailnoor.privatelm/overlay"
    private var overlayChannel: MethodChannel? = null
    private val agentChannelName = "com.orailnoor.privatelm/agent"
    private var agentChannel: MethodChannel? = null
    private val voiceChannelName = "com.orailnoor.privatelm/voice"
    private var voiceChannel: MethodChannel? = null
    // Native TTS, lazy: created on first speak, Arabic voice when
    // available, device default otherwise. An utterance asked for
    // before init finishes is queued, never dropped silently.
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var pendingUtterance: String? = null
    private val guestPtyChannelName = "com.orailnoor.privatelm/guestPty"
    private var guestPtyChannel: MethodChannel? = null
    private val guestPtyEventsName = "com.orailnoor.privatelm/guestPtyStream"
    private var guestPtyEvents: EventChannel? = null
    private var pendingImportResult: MethodChannel.Result? = null
    private var pendingModelsDir: String? = null
    private val monitoredInAppDownloads = ConcurrentHashMap.newKeySet<Long>()

    /** Session declared by QS tile / widget / shortcut before the
     *  Dart handler existed; delivered once the channel is up. */
    private var pendingSessionSource: String? = null

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        handleSessionIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleSessionIntent(intent)
    }

    private fun handleSessionIntent(intent: Intent?) {
        if (intent?.action != ACTION_START_SESSION) return
        val source = intent.getStringExtra("source") ?: "shortcut"
        val channel = overlayChannel
        if (channel == null) {
            pendingSessionSource = source
        } else {
            mainHandler.post {
                channel.invokeMethod(
                    "sessionStartRequest", mapOf("source" to source))
            }
        }
    }

    companion object {
        const val ACTION_START_SESSION =
            "com.orailnoor.privatelm.START_SESSION"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        importChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, importChannelName)
        importChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "pickAndImportModel" -> {
                    if (pendingImportResult != null) {
                        result.error("IMPORT_BUSY", "Another model import is already running.", null)
                        return@setMethodCallHandler
                    }
                    val modelsDir = call.argument<String>("modelsDir")
                    if (modelsDir.isNullOrBlank()) {
                        result.error("INVALID_DIR", "Models directory is missing.", null)
                        return@setMethodCallHandler
                    }
                    pendingModelsDir = modelsDir
                    pendingImportResult = result
                    openModelPicker()
                }
                "pickModelFolder" -> {
                    if (pendingFolderResult != null) {
                        result.error("PICK_BUSY", "A folder picker is already open.", null)
                        return@setMethodCallHandler
                    }
                    pendingFolderResult = result
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                    }
                    startActivityForResult(intent, folderRequestCode)
                }
                "importModelUri" -> {
                    val uriString = call.argument<String>("uri")
                    val modelsDir = call.argument<String>("modelsDir")
                    if (uriString.isNullOrBlank() || modelsDir.isNullOrBlank()) {
                        result.error("BAD_ARGS", "uri and modelsDir are required", null)
                        return@setMethodCallHandler
                    }
                    if (pendingImportResult != null) {
                        result.error("IMPORT_BUSY", "Another model import is already running.", null)
                        return@setMethodCallHandler
                    }
                    val uri = Uri.parse(uriString)
                    val size = sizeFor(uri)
                    if (size <= 0L) {
                        result.error("EMPTY_MODEL", "The file is empty or unreadable.", null)
                        return@setMethodCallHandler
                    }
                    pendingImportResult = result
                    pendingModelsDir = modelsDir
                    val destination = File(modelsDir, sanitizeFilename(displayNameFor(uri)))
                    copyUriToModel(uri, destination, size, destination.exists())
                }
                "downloadToDownloads" -> {
                    val url = call.argument<String>("url")
                    val filename = call.argument<String>("filename")
                    if (url.isNullOrBlank() || filename.isNullOrBlank()) {
                        result.error("INVALID_DOWNLOAD", "Model URL or filename is missing.", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val downloadId = enqueueDownloadToDownloads(url, filename)
                        result.success(mapOf("downloadId" to downloadId, "filename" to sanitizeFilename(filename)))
                    } catch (e: Exception) {
                        result.error("DOWNLOAD_FAILED", e.message ?: e.toString(), null)
                    }
                }
                "cancelDownloadToDownloads" -> {
                    val downloadId = (call.argument<Any>("downloadId") as? Number)?.toLong()
                    if (downloadId != null) {
                        try {
                            val manager = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
                            manager.remove(downloadId)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("CANCEL_FAILED", e.message ?: e.toString(), null)
                        }
                    } else {
                        result.error("INVALID_DOWNLOAD_ID", "Download ID is missing.", null)
                    }
                }
                "downloadModelInApp" -> {
                    val url = call.argument<String>("url")
                    val filename = call.argument<String>("filename")
                    val modelsDir = call.argument<String>("modelsDir")
                    if (url.isNullOrBlank() || filename.isNullOrBlank() || modelsDir.isNullOrBlank()) {
                        result.error("INVALID_DOWNLOAD", "URL, filename, or modelsDir is missing.", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val downloadId = enqueueDownloadInApp(url, filename, modelsDir)
                        result.success(mapOf("downloadId" to downloadId, "filename" to sanitizeFilename(filename)))
                    } catch (e: Exception) {
                        result.error("DOWNLOAD_FAILED", e.message ?: e.toString(), null)
                    }
                }
                "cancelDownloadInApp" -> {
                    val downloadId = (call.argument<Any>("downloadId") as? Number)?.toLong()
                    if (downloadId != null) {
                        try {
                            val manager = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
                            manager.remove(downloadId)
                            removeInAppDownload(downloadId)
                            val filename = call.argument<String>("filename")
                            if (!filename.isNullOrBlank()) {
                                val destFile = File(File(getExternalFilesDir(null), "temp_downloads"), sanitizeFilename(filename))
                                if (destFile.exists()) destFile.delete()
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("CANCEL_FAILED", e.message ?: e.toString(), null)
                        }
                    } else {
                        result.error("INVALID_DOWNLOAD_ID", "Download ID is missing.", null)
                    }
                }
                "getActiveDownloads" -> {
                    thread(name = "download-inapp-reconcile") {
                        try {
                            val activeList = reconcileInAppDownloads()
                            mainHandler.post { result.success(activeList) }
                        } catch (e: java.lang.Exception) {
                            mainHandler.post {
                                result.error("QUERY_FAILED", e.message ?: e.toString(), null)
                            }
                        }
                    }
                }
                "saveToDownloads" -> {
                    val path = call.argument<String>("path")
                    val name = call.argument<String>("name")
                    if (path.isNullOrBlank() || name.isNullOrBlank()) {
                        result.error("BAD_ARGS", "path and name are required", null)
                        return@setMethodCallHandler
                    }
                    thread(name = "save-to-downloads") {
                        try {
                            val saved = saveFileToDownloads(File(path), name)
                            mainHandler.post { result.success(saved) }
                        } catch (e: Exception) {
                            emitProgress("save:$name", 0, 0, 0.0, "Save failed")
                            mainHandler.post {
                                result.error("SAVE_FAILED", e.message ?: e.toString(), null)
                            }
                        }
                    }
                }
                "downloadUpdate" -> {
                    val url = call.argument<String>("url")
                    val filename = call.argument<String>("filename")
                    if (url.isNullOrBlank() || filename.isNullOrBlank()) {
                        result.error("BAD_ARGS", "url and filename are required", null)
                        return@setMethodCallHandler
                    }
                    try {
                        result.success(enqueueUpdateDownload(url, filename))
                    } catch (e: Exception) {
                        result.error("DOWNLOAD_FAILED", e.message ?: e.toString(), null)
                    }
                }
                "cancelUpdateDownload" -> {
                    val id = (call.argument<Any>("downloadId") as? Number)?.toLong()
                    if (id != null) {
                        val manager = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
                        manager.remove(id)
                    }
                    result.success(null)
                }
                "installApk" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrBlank() || !File(path).exists()) {
                        result.error("BAD_ARGS", "APK not found", null)
                        return@setMethodCallHandler
                    }
                    try {
                        result.success(installApk(File(path)))
                    } catch (e: Exception) {
                        result.error("INSTALL_FAILED", e.message ?: e.toString(), null)
                    }
                }
                "restartApp" -> {
                    restartApp()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        overlayChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, overlayChannelName)
        // Bubble panel actions -> Dart (OverlayService handler).
        BubbleService.onCommand = { text ->
            mainHandler.post {
                overlayChannel?.invokeMethod(
                    "bubbleCommand", mapOf("text" to text)
                )
            }
        }
        BubbleService.onStop = {
            mainHandler.post { overlayChannel?.invokeMethod("bubbleStop", null) }
        }
        BubbleService.onVoice = {
            mainHandler.post { overlayChannel?.invokeMethod("bubbleVoice", null) }
        }
        BubbleService.onSessionStop = {
            mainHandler.post { overlayChannel?.invokeMethod("sessionStop", null) }
        }
        BubbleService.onSessionPause = {
            mainHandler.post {
                overlayChannel?.invokeMethod("sessionPauseToggle", null)
            }
        }
        pendingSessionSource?.let { source ->
            pendingSessionSource = null
            mainHandler.post {
                overlayChannel?.invokeMethod(
                    "sessionStartRequest", mapOf("source" to source))
            }
        }
        overlayChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "canDrawOverlays" -> result.success(Settings.canDrawOverlays(this))
                "requestOverlayPermission" -> {
                    if (Settings.canDrawOverlays(this)) {
                        result.success(true)
                        return@setMethodCallHandler
                    }
                    val intent = Intent(
                        Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                        Uri.parse("package:$packageName")
                    )
                    startActivity(intent)
                    result.success(true)
                }
                "openAccessibilitySettings" -> {
                    startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                    result.success(true)
                }
                "startBubble" -> {
                    if (!Settings.canDrawOverlays(this)) {
                        result.error(
                            "NO_OVERLAY_PERMISSION",
                            "Draw over other apps is not granted.",
                            null
                        )
                        return@setMethodCallHandler
                    }
                    BubbleService.overlayWanted = true
                    val intent = Intent(this, BubbleService::class.java)
                        .setAction(BubbleService.ACTION_SHOW_BUBBLE)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        startForegroundService(intent)
                    } else {
                        startService(intent)
                    }
                    result.success(true)
                }
                "stopBubble" -> {
                    // Dismiss the overlay only: a live declared
                    // session keeps its merged notification.
                    if (BubbleService.instance != null) {
                        startService(
                            Intent(this, BubbleService::class.java)
                                .setAction(BubbleService.ACTION_STOP))
                    } else {
                        BubbleService.overlayWanted = false
                    }
                    result.success(true)
                }
                "isBubbleRunning" -> result.success(BubbleService.isRunning)
                "setAgentStatus" -> {
                    BubbleService.agentStatus =
                        call.argument<String>("status") ?: ""
                    BubbleService.agentWorking =
                        call.argument<Boolean>("working") ?: false
                    BubbleService.instance?.refreshFromStatics()
                    result.success(null)
                }
                "setBubbleLabels" -> {
                    val args = call.arguments as? Map<*, *>
                    BubbleService.labels = args?.entries
                        ?.associate { it.key.toString() to it.value.toString() }
                        ?: emptyMap()
                    BubbleService.instance?.refreshFromStatics()
                    result.success(null)
                }
                "setListening" -> {
                    BubbleService.listening =
                        call.argument<Boolean>("listening") ?: false
                    BubbleService.instance?.refreshFromStatics()
                    result.success(null)
                }
                "setServerRunning" -> {
                    BubbleService.serverRunning =
                        call.argument<Boolean>("running") ?: false
                    if (BubbleService.isRunning &&
                        BubbleService.instance != null) {
                        // Nudge the service so onStartCommand repaints the
                        // bubble dot now instead of on the next bubble start.
                        startService(Intent(this, BubbleService::class.java))
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        agentChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, agentChannelName)
        agentChannel?.setMethodCallHandler { call, result ->
            // Wireless debugging does not need the accessibility service.
            if (call.method == "agentWirelessStatus") {
                result.success(AdbWireless.status(this))
                return@setMethodCallHandler
            }
            if (call.method == "agentWirelessShell") {
                val command = call.argument<String>("command").orEmpty()
                val connectPort =
                    (call.argument<Any>("connectPort") as? Number)?.toInt() ?: 0
                thread {
                    // A throwable escaping this raw thread would kill the
                    // whole process (Adjacent crash logs from 2026-12-08
                    // prove it). Convert any Throwable — Exception or
                    // Error — into a result the model can read.
                    val output = try {
                        AdbWireless.shell(this, command, connectPort)
                    } catch (t: Throwable) {
                        "error: wireless shell failed (" +
                            (t.message ?: t.toString()) + ")"
                    }
                    mainHandler.post { result.success(output) }
                }
                return@setMethodCallHandler
            }
            if (call.method == "agentWirelessPair") {
                val port = (call.argument<Any>("port") as? Number)?.toInt() ?: 0
                val code = call.argument<String>("code").orEmpty()
                thread {
                    // Same guard as agentWirelessShell: never let a
                    // throwable from the pairing call kill the app.
                    val output = try {
                        AdbWireless.pair(this, port, code)
                    } catch (t: Throwable) {
                        "error: wireless pairing failed (" +
                            (t.message ?: t.toString()) + ")"
                    }
                    mainHandler.post { result.success(output) }
                }
                return@setMethodCallHandler
            }
            if (call.method == "agentWirelessUnpair") {
                AdbWireless.unpair(this)
                result.success(true)
                return@setMethodCallHandler
            }
            // Whether our accessibility service is enabled, read from
            // the system settings (not from the live service instance,
            // which only exists while the service is bound). The agent
            // only learns about the tap/click tools when this is true.
            if (call.method == "agentAccessibilityEnabled") {
                result.success(accessibilityEnabledInSettings())
                return@setMethodCallHandler
            }
            // Enabled in Settings vs actually bound right now: Samsung
            // can kill the bound service while the setting stays on,
            // and the honest Settings row must say which state it is.
            if (call.method == "agentAccessibilityState") {
                result.success(mapOf(
                    "enabled" to accessibilityEnabledInSettings(),
                    "bound" to (PrivateLmAccessibilityService.instance != null),
                    "diedAt" to PrivateLmAccessibilityService.diedAtMillis,
                ))
                return@setMethodCallHandler
            }
            if (call.method == "agentControlSessionStart") {
                BubbleService.updateSession(
                    this, true, "MindLoca يتحكم بالهاتف الآن",
                    "جلسة معلنة بموافقتك — الإيقاف من هنا فوراً", false)
                result.success(true)
                return@setMethodCallHandler
            }
            if (call.method == "agentControlSessionStop") {
                BubbleService.updateSession(this, false, "", "", false)
                result.success(true)
                return@setMethodCallHandler
            }
            if (call.method == "agentControlSessionUpdate") {
                BubbleService.updateSession(
                    this,
                    call.argument<Boolean>("show") == true,
                    call.argument<String>("label") ?: "",
                    call.argument<String>("status") ?: "",
                    call.argument<Boolean>("paused") == true,
                )
                result.success(true)
                return@setMethodCallHandler
            }
            if (call.method == "agentControlSessionState") {
                result.success(mapOf(
                    "active" to BubbleService.sessionActive,
                    "stoppedByUser" to BubbleService.stoppedByUser,
                    "paused" to BubbleService.sessionPaused,
                ))
                return@setMethodCallHandler
            }
            // Phone-agent actions that never needed accessibility:
            // they run even while the service is unbound, so they sit
            // before the service-null gate below.
            if (call.method == "agentOpenApp") {
                val query = call.argument<String>("query").orEmpty()
                result.success(
                    PrivateLmAccessibilityService.openApp(this, query))
                return@setMethodCallHandler
            }
            if (call.method == "agentCopyText") {
                val text = call.argument<String>("text").orEmpty()
                result.success(
                    PrivateLmAccessibilityService.copyText(this, text))
                return@setMethodCallHandler
            }
            if (call.method == "agentSetAlarm") {
                val hour = (call.argument<Any>("hour") as? Number)?.toInt() ?: -1
                val minute =
                    (call.argument<Any>("minute") as? Number)?.toInt() ?: -1
                val label = call.argument<String>("label").orEmpty()
                result.success(PrivateLmAccessibilityService.setAlarm(
                    this, hour, minute, label))
                return@setMethodCallHandler
            }
            if (call.method == "agentOpenMessageComposer") {
                val app = call.argument<String>("app").orEmpty()
                val recipient =
                    call.argument<String>("recipient").orEmpty()
                val text = call.argument<String>("text").orEmpty()
                result.success(
                    PrivateLmAccessibilityService.openMessageComposer(
                        this, app, recipient, text))
                return@setMethodCallHandler
            }
            if (call.method == "agentCreateReminder") {
                val title = call.argument<String>("title").orEmpty()
                val epochMillis =
                    (call.argument<Any>("epochMillis") as? Number)?.toLong() ?: 0L
                result.success(PrivateLmAccessibilityService.createReminder(
                    this, title, epochMillis))
                return@setMethodCallHandler
            }
            // Linux guest: setup and agent tools. No accessibility needed.
            if (call.method == "agentGuestSetupStart") {
                GuestSetup.start(this)
                result.success(mapOf("started" to true))
                return@setMethodCallHandler
            }
            if (call.method == "agentGuestSetupStatus") {
                result.success(GuestSetup.status(this))
                return@setMethodCallHandler
            }
            if (call.method == "agentGuestSetupRetry") {
                GuestSetup.retryPackages(this)
                result.success(mapOf("started" to true))
                return@setMethodCallHandler
            }
            if (call.method == "agentGuestShell") {
                val command = call.argument<String>("command").orEmpty()
                val timeout = (call.argument<Any>("timeout") as? Number)?.toLong() ?: 30L
                thread {
                    val output = GuestSession.execute(this, command, timeout)
                    mainHandler.post { result.success(output) }
                }
                return@setMethodCallHandler
            }
            if (call.method == "agentGuestWrite") {
                val path = call.argument<String>("path").orEmpty()
                val content = call.argument<String>("content").orEmpty()
                thread {
                    val output = GuestSession.writeFile(this, path, content)
                    mainHandler.post { result.success(output) }
                }
                return@setMethodCallHandler
            }
            if (call.method == "agentGuestRead") {
                val path = call.argument<String>("path").orEmpty()
                thread {
                    val output = GuestSession.readFile(this, path)
                    mainHandler.post { result.success(output) }
                }
                return@setMethodCallHandler
            }
            if (call.method == "agentGuestReadBytes") {
                val path = call.argument<String>("path").orEmpty()
                thread {
                    val bytes = GuestSession.readFileBytes(this, path)
                    val output = if (bytes == null) {
                        "guestRead failed: not found, unreadable, or over "
                            "100 KB ($path)"
                    } else {
                        // NO_WRAP: Dart's base64Decode throws on the
                        // newlines DEFAULT inserts every 76 chars.
                        android.util.Base64.encodeToString(
                            bytes, android.util.Base64.NO_WRAP)
                    }
                    mainHandler.post { result.success(output) }
                }
                return@setMethodCallHandler
            }
            if (call.method == "agentGuestList") {
                val path = call.argument<String>("path").orEmpty()
                thread {
                    val output = GuestSession.listDir(this, path)
                    mainHandler.post { result.success(output) }
                }
                return@setMethodCallHandler
            }
            if (call.method == "agentGuestWriteBytes") {
                val path = call.argument<String>("path").orEmpty()
                val base64 = call.argument<String>("contentBase64").orEmpty()
                thread {
                    val bytes = try {
                        android.util.Base64.decode(
                            base64, android.util.Base64.DEFAULT)
                    } catch (_: Exception) {
                        null
                    }
                    val output = if (bytes == null) {
                        "guestWriteDocx failed: content is not valid base64"
                    } else {
                        GuestSession.writeFileBytes(this, path, bytes)
                    }
                    mainHandler.post { result.success(output) }
                }
                return@setMethodCallHandler
            }
            if (call.method == "agentGuestShare") {
                val path = call.argument<String>("path").orEmpty()
                thread {
                    val output = shareGuestFile(path)
                    mainHandler.post { result.success(output) }
                }
                return@setMethodCallHandler
            }
            if (call.method == "agentGuestStop") {
                GuestSession.stop()
                result.success(true)
                return@setMethodCallHandler
            }
            if (call.method == "agentGuestInterrupt") {
                GuestSession.requestInterrupt()
                result.success(true)
                return@setMethodCallHandler
            }
            val service = PrivateLmAccessibilityService.instance
            if (service == null) {
                result.error(
                    "SERVICE_NOT_ENABLED",
                    "PrivateLM accessibility service is not enabled.",
                    null
                )
                return@setMethodCallHandler
            }
            try {
                when (call.method) {
                    "agentTap" -> {
                        val x = call.argument<Number>("x")?.toFloat() ?: 0f
                        val y = call.argument<Number>("y")?.toFloat() ?: 0f
                        result.success(service.tap(x, y))
                    }
                    "agentSwipe" -> {
                        val x1 = call.argument<Number>("x1")?.toFloat() ?: 0f
                        val y1 = call.argument<Number>("y1")?.toFloat() ?: 0f
                        val x2 = call.argument<Number>("x2")?.toFloat() ?: 0f
                        val y2 = call.argument<Number>("y2")?.toFloat() ?: 0f
                        result.success(service.swipe(x1, y1, x2, y2, 500))
                    }
                    "agentBack" -> result.success(service.back())
                    "agentHome" -> result.success(service.home())
                    "agentRecents" -> result.success(service.recents())
                    "agentClickText" -> {
                        val text = call.argument<String>("text").orEmpty()
                        result.success(if (text.isEmpty()) false else service.clickText(text))
                    }
                    "agentTypeText" -> {
                        val text = call.argument<String>("text").orEmpty()
                        result.success(
                            if (text.isEmpty()) false else service.typeText(text))
                    }
                    "agentTypeTextGuarded" -> {
                        val text = call.argument<String>("text").orEmpty()
                        result.success(service.typeTextGuarded(text))
                    }
                    "agentScreenState" -> result.success(service.screenState())
                    "agentShowCursor" -> {
                        fun arg(name: String) =
                            call.argument<Number>(name)?.toFloat() ?: 0f
                        result.success(service.showCursor(
                            arg("x"), arg("y"),
                            arg("left"), arg("top"),
                            arg("right"), arg("bottom")))
                    }
                    "agentClearCursor" -> {
                        service.clearCursor()
                        result.success(true)
                    }
                    "agentDumpScreen" -> {
                        // dumpScreen polls up to ~2s for the
                        // just-opened app's window to settle —
                        // never sleep on the main thread.
                        thread {
                            val dump = try {
                                service.dumpScreen()
                            } catch (e: Exception) {
                                Log.w("PrivateLmA11y", "dumpScreen failed", e)
                                ""
                            }
                            mainHandler.post { result.success(dump) }
                        }
                    }
                    "agentVisionScreen" -> {
                        // Phase 4: screenshot for the vision
                        // fallback. Async callback; bytes + size +
                        // density, or an error code the Dart side
                        // words honestly. Never stored here.
                        service.takeScreenshotPng { bytes, w, h, density, error ->
                            mainHandler.post {
                                if (bytes != null) {
                                    result.success(mapOf(
                                        "bytes" to bytes,
                                        "width" to w,
                                        "height" to h,
                                        "density" to density
                                    ))
                                } else {
                                    result.success(mapOf(
                                        "error" to (error ?: "unknown")
                                    ))
                                }
                            }
                        }
                    }
                    "agentForegroundPackage" -> {
                        // Phone Bot safety: which app is in front, and
                        // whether it is the default launcher (nothing
                        // to disturb on the home screen). Null package
                        // means no active window — the Dart side fails
                        // closed and does not tap.
                        val pkg = service.foregroundPackage()
                        val launcher = defaultLauncherPackage()
                        result.success(mapOf(
                            "package" to pkg,
                            "isLauncher" to (pkg != null && pkg == launcher)
                        ))
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("AGENT_FAILED", e.message ?: e.toString(), null)
            }
        }

        voiceChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, voiceChannelName)
        voiceChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "speak" -> {
                    val text = call.argument<String>("text").orEmpty()
                    val locale = call.argument<String>("locale") ?: "ar"
                    result.success(speakText(text, locale))
                }
                "stop" -> {
                    pendingUtterance = null
                    tts?.stop()
                    result.success(true)
                }
                "audioEffects" -> {
                    // Honest capability report: Android audio
                    // effects attach to an AudioRecord session;
                    // SpeechRecognizer owns its capture, so these
                    // cannot be forced onto it from outside. The
                    // system recogniser applies its own noise
                    // suppression internally; our VAD gate is the
                    // trigger suppression we control.
                    result.success(mapOf(
                        "noiseSuppressor" to
                            android.media.audiofx.NoiseSuppressor.isAvailable(),
                        "echoCanceler" to
                            android.media.audiofx.AcousticEchoCanceler.isAvailable(),
                        "gainControl" to
                            android.media.audiofx.AutomaticGainControl.isAvailable()
                    ))
                }
                "openVoiceSettings" -> {
                    // Where the user downloads the on-device Arabic
                    // language pack (offline recognition).
                    try {
                        startActivity(Intent(
                            android.provider.Settings.ACTION_VOICE_INPUT_SETTINGS))
                        result.success(true)
                    } catch (e: Exception) {
                        try {
                            startActivity(Intent(
                                android.provider.Settings.ACTION_SETTINGS))
                            result.success(true)
                        } catch (e2: Exception) {
                            result.success(false)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }

        guestPtyEvents = EventChannel(flutterEngine.dartExecutor.binaryMessenger, guestPtyEventsName)
        guestPtyEvents?.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                GuestPty.setEventSink(events)
            }

            override fun onCancel(arguments: Any?) {
                GuestPty.setEventSink(null)
            }
        })

        guestPtyChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, guestPtyChannelName)
        guestPtyChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "guestPtyStart" -> {
                    val rows = (call.argument<Any>("rows") as? Number)?.toInt() ?: 24
                    val cols = (call.argument<Any>("cols") as? Number)?.toInt() ?: 80
                    thread {
                        val error = GuestPty.start(this, rows, cols)
                        mainHandler.post {
                            if (error == null) result.success(mapOf("started" to true))
                            else result.error("PTY_FAILED", error, null)
                        }
                    }
                }
                "guestPtyWrite" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    if (bytes != null) GuestPty.write(bytes)
                    result.success(null)
                }
                "guestPtyResize" -> {
                    val rows = (call.argument<Any>("rows") as? Number)?.toInt() ?: 24
                    val cols = (call.argument<Any>("cols") as? Number)?.toInt() ?: 80
                    GuestPty.resize(rows, cols)
                    result.success(null)
                }
                "guestPtyStop" -> {
                    GuestPty.stop()
                    result.success(null)
                }
                "guestPtyRunning" -> result.success(GuestPty.isRunning())
                else -> result.notImplemented()
            }
        }

    }

    /**
     * Speaks [text] with Android TextToSpeech: lazy init, Arabic
     * locale when the engine has it, device default otherwise.
     * Returns false only for empty text; an utterance asked for
     * during init is queued and spoken when ready. Logged (length
     * only, never the text) so a device test can prove invocation.
     */
    private fun speakText(text: String, localeTag: String): Boolean {
        if (text.isBlank()) return false
        Log.i("VoiceTts", "speak invoked len=${text.length} locale=$localeTag")
        val engine = tts
        if (engine != null && ttsReady) {
            applyTtsLocale(engine, localeTag)
            engine.speak(text, TextToSpeech.QUEUE_FLUSH, null, "mindloca")
            return true
        }
        pendingUtterance = text
        if (engine == null) {
            tts = TextToSpeech(applicationContext) { status ->
                ttsReady = status == TextToSpeech.SUCCESS
                Log.i("VoiceTts", "tts init status=$status ready=$ttsReady")
                val queued = pendingUtterance
                pendingUtterance = null
                if (ttsReady && queued != null) {
                    tts?.let {
                        applyTtsLocale(it, localeTag)
                        it.speak(
                            queued, TextToSpeech.QUEUE_FLUSH, null,
                            "mindloca")
                    }
                }
            }
        }
        return true
    }

    private fun applyTtsLocale(engine: TextToSpeech, localeTag: String) {
        val wanted = Locale.forLanguageTag(localeTag.replace('_', '-'))
        val result = engine.setLanguage(wanted)
        if (result == TextToSpeech.LANG_MISSING_DATA ||
            result == TextToSpeech.LANG_NOT_SUPPORTED
        ) {
            Log.i("VoiceTts", "locale $localeTag unsupported, using default")
            engine.setLanguage(Locale.getDefault())
        }
    }

    override fun onDestroy() {
        tts?.stop()
        tts?.shutdown()
        tts = null
        super.onDestroy()
    }

    /**
     * The package of the default home-screen launcher, or null when
     * none resolves. The Phone Bot safety gate uses it to recognise
     * the home screen, where a tap disturbs nothing.
     */
    private fun defaultLauncherPackage(): String? {
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME)
        val resolve = packageManager.resolveActivity(
            intent, PackageManager.MATCH_DEFAULT_ONLY
        )
        return resolve?.activityInfo?.packageName
    }

    /**
     * Whether our accessibility service is switched on in system
     * Settings — distinct from bound (the live instance), which
     * Samsung battery saving can kill while the setting stays on.
     */
    private fun accessibilityEnabledInSettings(): Boolean {
        val enabled = try {
            Settings.Secure.getInt(
                contentResolver,
                Settings.Secure.ACCESSIBILITY_ENABLED, 0) == 1
        } catch (_: Exception) {
            false
        }
        val services = try {
            Settings.Secure.getString(
                contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES)
                .orEmpty()
        } catch (_: Exception) {
            ""
        }
        // The system stores the service as the flattened
        // ComponentName form "pkg/pkg.Class" — the shorthand
        // "pkg/.Class" never equals it, so comparing against
        // the shorthand alone always read false (live proof
        // 2026-12-07, test #18: the service was enabled and
        // bound, yet the agent never saw its tools). Accept
        // both forms so the check survives either spelling.
        val oursFlattened =
            "com.orailnoor.privatelm/com.orailnoor.privatelm.PrivateLmAccessibilityService"
        val oursShort =
            "com.orailnoor.privatelm/.PrivateLmAccessibilityService"
        return enabled && services.split(":").any {
            it == oursFlattened || it == oursShort
        }
    }

    private fun updatesDir(): File =
        File(getExternalFilesDir(null), "updates").apply { mkdirs() }

    /** Downloads a release APK into the app's updates folder, reporting
     *  progress as "update:<filename>". */
    private fun enqueueUpdateDownload(url: String, filename: String): Long {
        val safeName = sanitizeFilename(filename)
        val destFile = File(updatesDir(), safeName)
        if (destFile.exists()) destFile.delete()
        val key = "update:$safeName"

        val request = DownloadManager.Request(Uri.parse(url)).apply {
            setTitle("PrivateLM update")
            setDescription(safeName)
            setMimeType("application/vnd.android.package-archive")
            setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE)
            setAllowedOverMetered(true)
            setAllowedOverRoaming(true)
            setDestinationUri(Uri.fromFile(destFile))
        }
        val manager = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
        val downloadId = manager.enqueue(request)

        thread(name = "update-monitor-$downloadId") {
            var lastBytes = 0L
            var lastTime = System.currentTimeMillis()
            while (true) {
                Thread.sleep(500)
                val cursor = manager.query(DownloadManager.Query().setFilterById(downloadId))
                if (cursor == null) {
                    emitProgress(key, 0, 0, 0.0, "Update cancelled")
                    break
                }
                val done = cursor.use {
                    if (!it.moveToFirst()) {
                        emitProgress(key, 0, 0, 0.0, "Update cancelled")
                        return@use true
                    }
                    val status = it.getInt(it.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS))
                    val downloaded = it.getLong(it.getColumnIndexOrThrow(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR))
                    val total = it.getLong(it.getColumnIndexOrThrow(DownloadManager.COLUMN_TOTAL_SIZE_BYTES))
                    when (status) {
                        DownloadManager.STATUS_SUCCESSFUL -> {
                            emitProgress(key, total, total, 0.0, "Update downloaded")
                            true
                        }
                        DownloadManager.STATUS_FAILED -> {
                            val reason = it.getInt(it.getColumnIndexOrThrow(DownloadManager.COLUMN_REASON))
                            destFile.delete()
                            emitProgress(key, downloaded, total, 0.0, "Update failed: $reason")
                            true
                        }
                        else -> {
                            val now = System.currentTimeMillis()
                            val secs = (now - lastTime) / 1000.0
                            val speed = if (secs > 0 && downloaded > lastBytes) (downloaded - lastBytes) / secs else 0.0
                            lastBytes = downloaded
                            lastTime = now
                            emitProgress(key, downloaded, total, speed, "Downloading update...")
                            false
                        }
                    }
                }
                if (done) break
            }
        }
        return downloadId
    }

    /** Hands an APK to the system installer. Returns "needs_permission" when
     *  the user still has to allow installs from this app. */
    private fun installApk(file: File): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()
        ) {
            val intent = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:$packageName")
            )
            startActivity(intent)
            return "needs_permission"
        }
        val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        startActivity(intent)
        return "started"
    }

    private fun restartApp() {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        if (launchIntent == null) {
            finishAffinity()
            return
        }
        launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
        val pendingIntent = PendingIntent.getActivity(
            this,
            9208,
            launchIntent,
            PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val alarmManager = getSystemService(Context.ALARM_SERVICE) as AlarmManager
        alarmManager.set(
            AlarmManager.RTC,
            System.currentTimeMillis() + 350L,
            pendingIntent
        )
        finishAffinity()
        exitProcess(0)
    }

    private fun enqueueDownloadToDownloads(url: String, filename: String): Long {
        val safeName = sanitizeFilename(filename)
        val request = DownloadManager.Request(Uri.parse(url)).apply {
            setTitle(safeName)
            setDescription("Downloading AI model")
            setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
            setAllowedOverMetered(true)
            setAllowedOverRoaming(true)
            setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, safeName)
            addRequestHeader("User-Agent", "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36")
            addRequestHeader("Accept", "*/*")
        }
        val manager = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
        val downloadId = manager.enqueue(request)

        thread(name = "download-monitor-$downloadId") {
            var isFinished = false
            var lastBytes = 0L
            var lastTime = System.currentTimeMillis()
            var lastReportedSpeed = 0.0

            while (!isFinished) {
                Thread.sleep(1000)
                val query = DownloadManager.Query().setFilterById(downloadId)
                manager.query(query)?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val statusIndex = cursor.getColumnIndex(DownloadManager.COLUMN_STATUS)
                        val bytesDownloadedIndex = cursor.getColumnIndex(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR)
                        val bytesTotalIndex = cursor.getColumnIndex(DownloadManager.COLUMN_TOTAL_SIZE_BYTES)

                        if (statusIndex >= 0 && bytesDownloadedIndex >= 0 && bytesTotalIndex >= 0) {
                            val status = cursor.getInt(statusIndex)
                            val downloaded = cursor.getLong(bytesDownloadedIndex)
                            val total = cursor.getLong(bytesTotalIndex)

                            val now = System.currentTimeMillis()
                            val elapsedSeconds = (now - lastTime) / 1000.0
                            var bytesPerSecond = 0.0

                            if (downloaded > lastBytes) {
                                bytesPerSecond = if (elapsedSeconds > 0) ((downloaded - lastBytes) / elapsedSeconds) else 0.0
                                lastBytes = downloaded
                                lastTime = now
                                lastReportedSpeed = bytesPerSecond
                            } else {
                                if (elapsedSeconds > 3.0) {
                                    lastReportedSpeed = 0.0
                                }
                                bytesPerSecond = lastReportedSpeed
                            }

                            if (status == DownloadManager.STATUS_SUCCESSFUL) {
                                isFinished = true
                                emitProgress(safeName, total, total, 0.0, "Download complete")
                            } else if (status == DownloadManager.STATUS_FAILED) {
                                isFinished = true
                                emitProgress(safeName, downloaded, total, 0.0, "Download failed")
                            } else {
                                emitProgress(safeName, downloaded, total, bytesPerSecond, "Downloading to phone...")
                            }
                        }
                    } else {
                        isFinished = true
                        emitProgress(safeName, 0, 0, 0.0, "Download cancelled")
                    }
                } ?: run {
                    isFinished = true
                }
            }
        }
        return downloadId
    }

    private fun enqueueDownloadInApp(url: String, filename: String, modelsDir: String): Long {
        val safeName = sanitizeFilename(filename)
        val tempDownloadsDir = File(getExternalFilesDir(null), "temp_downloads")
        tempDownloadsDir.mkdirs()
        val destFile = File(tempDownloadsDir, safeName)
        if (destFile.exists()) destFile.delete()

        val request = DownloadManager.Request(Uri.parse(url)).apply {
            setTitle(safeName)
            setDescription("Downloading local AI model")
            setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE)
            setAllowedOverMetered(true)
            setAllowedOverRoaming(true)
            setDestinationUri(Uri.fromFile(destFile))
            addRequestHeader("User-Agent", "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36")
            addRequestHeader("Accept", "*/*")
        }
        val manager = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
        val downloadId = manager.enqueue(request)
        persistInAppDownload(downloadId, safeName, modelsDir)
        monitorInAppDownload(downloadId, safeName, modelsDir)
        return downloadId
    }

    private fun monitorInAppDownload(downloadId: Long, safeName: String, modelsDir: String) {
        if (!monitoredInAppDownloads.add(downloadId)) return
        val manager = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
        val destFile = File(File(getExternalFilesDir(null), "temp_downloads"), safeName)
        thread(name = "download-inapp-monitor-$downloadId") {
            var isFinished = false
            var lastBytes = 0L
            var lastTime = System.currentTimeMillis()
            var lastReportedSpeed = 0.0
            // Some OEM ROMs (OriginOS, HyperOS, RedMagic OS) leave DownloadManager
            // jobs PENDING/PAUSED forever. If nothing arrives at all within this
            // window, give up so the app can fall back to its own downloader.
            val stallTimeoutMs = 30_000L
            var noBytesSince = System.currentTimeMillis()

            while (!isFinished) {
                Thread.sleep(1000)
                val query = DownloadManager.Query().setFilterById(downloadId)
                manager.query(query)?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val statusIndex = cursor.getColumnIndex(DownloadManager.COLUMN_STATUS)
                        val bytesDownloadedIndex = cursor.getColumnIndex(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR)
                        val bytesTotalIndex = cursor.getColumnIndex(DownloadManager.COLUMN_TOTAL_SIZE_BYTES)

                        if (statusIndex >= 0 && bytesDownloadedIndex >= 0 && bytesTotalIndex >= 0) {
                            val status = cursor.getInt(statusIndex)
                            val downloaded = cursor.getLong(bytesDownloadedIndex)
                            val total = cursor.getLong(bytesTotalIndex)

                            val now = System.currentTimeMillis()
                            val elapsedSeconds = (now - lastTime) / 1000.0
                            var bytesPerSecond = 0.0

                            if (downloaded > lastBytes) {
                                bytesPerSecond = if (elapsedSeconds > 0) ((downloaded - lastBytes) / elapsedSeconds) else 0.0
                                lastBytes = downloaded
                                lastTime = now
                                lastReportedSpeed = bytesPerSecond
                            } else {
                                if (elapsedSeconds > 3.0) {
                                    lastReportedSpeed = 0.0
                                }
                                bytesPerSecond = lastReportedSpeed
                            }

                            val reasonIndex = cursor.getColumnIndex(DownloadManager.COLUMN_REASON)
                            val reason = if (reasonIndex >= 0) cursor.getInt(reasonIndex) else 0
                            if (downloaded > 0) noBytesSince = now

                            if (status == DownloadManager.STATUS_SUCCESSFUL) {
                                isFinished = true
                                finalizeInAppDownload(downloadId, safeName, modelsDir, downloaded, total)
                            } else if (status == DownloadManager.STATUS_FAILED) {
                                isFinished = true
                                removeInAppDownload(downloadId)
                                emitProgress(safeName, downloaded, total, 0.0,
                                    "Download failed: ${failureReason(reason)}")
                            } else if (downloaded == 0L && now - noBytesSince > stallTimeoutMs) {
                                isFinished = true
                                manager.remove(downloadId)
                                removeInAppDownload(downloadId)
                                emitProgress(safeName, 0, total, 0.0, "Download stalled")
                            } else {
                                val label = when (status) {
                                    DownloadManager.STATUS_PENDING -> "Waiting to start..."
                                    DownloadManager.STATUS_PAUSED -> pausedReason(reason)
                                    else -> "Downloading..."
                                }
                                emitProgress(safeName, downloaded, total, bytesPerSecond, label)
                            }
                        }
                    } else {
                        isFinished = true
                        removeInAppDownload(downloadId)
                        emitProgress(safeName, 0, 0, 0.0, "Download cancelled")
                    }
                } ?: run {
                    isFinished = true
                }
            }
            monitoredInAppDownloads.remove(downloadId)
        }
    }

    private fun pausedReason(reason: Int): String = when (reason) {
        DownloadManager.PAUSED_WAITING_FOR_NETWORK -> "Paused: waiting for network"
        DownloadManager.PAUSED_QUEUED_FOR_WIFI -> "Paused: waiting for Wi-Fi"
        DownloadManager.PAUSED_WAITING_TO_RETRY -> "Paused: retrying"
        else -> "Paused"
    }

    private fun failureReason(reason: Int): String = when (reason) {
        DownloadManager.ERROR_INSUFFICIENT_SPACE -> "not enough storage space"
        DownloadManager.ERROR_DEVICE_NOT_FOUND -> "storage not available"
        DownloadManager.ERROR_TOO_MANY_REDIRECTS -> "too many redirects"
        DownloadManager.ERROR_HTTP_DATA_ERROR -> "network data error"
        DownloadManager.ERROR_CANNOT_RESUME -> "cannot resume"
        DownloadManager.ERROR_FILE_ERROR -> "file error"
        in 400..599 -> "server returned HTTP $reason"
        else -> "error $reason"
    }

    private fun finalizeInAppDownload(
        downloadId: Long,
        safeName: String,
        modelsDir: String,
        downloaded: Long,
        total: Long,
    ) {
        val destFile = File(File(getExternalFilesDir(null), "temp_downloads"), safeName)
        try {
            emitProgress(safeName, downloaded, total, 0.0, "Importing to app storage...")
            val targetFile = File(modelsDir, safeName)
            targetFile.parentFile?.mkdirs()
            val partFile = File(targetFile.parentFile, "${targetFile.name}.part")
            if (partFile.exists()) partFile.delete()
            if (!destFile.exists()) {
                if (targetFile.exists() && targetFile.length() > 0L) {
                    removeInAppDownload(downloadId)
                    emitProgress(safeName, total, total, 0.0, "Download complete")
                    return
                }
                throw IllegalStateException("Downloaded temporary file is missing.")
            }
            destFile.copyTo(partFile, overwrite = true)
            if (targetFile.exists()) targetFile.delete()
            if (!partFile.renameTo(targetFile)) {
                throw IllegalStateException("Unable to finalize downloaded model.")
            }
            destFile.delete()
            removeInAppDownload(downloadId)
            emitProgress(safeName, total, total, 0.0, "Download complete")
        } catch (e: Exception) {
            Log.e("MainActivity", "Failed to import downloaded model: ${e.message}", e)
            emitProgress(safeName, downloaded, total, 0.0, "Download failed: import error")
        }
    }

    private fun persistInAppDownload(downloadId: Long, filename: String, modelsDir: String) {
        val record = JSONObject()
            .put("filename", filename)
            .put("modelsDir", modelsDir)
        getSharedPreferences("in_app_downloads", Context.MODE_PRIVATE)
            .edit()
            .putString(downloadId.toString(), record.toString())
            .apply()
    }

    private fun removeInAppDownload(downloadId: Long) {
        getSharedPreferences("in_app_downloads", Context.MODE_PRIVATE)
            .edit()
            .remove(downloadId.toString())
            .apply()
    }

    private fun reconcileInAppDownloads(): List<Map<String, Any>> {
        val manager = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
        val preferences = getSharedPreferences("in_app_downloads", Context.MODE_PRIVATE)
        val activeList = mutableListOf<Map<String, Any>>()
        for ((idText, rawRecord) in preferences.all) {
            val downloadId = idText.toLongOrNull() ?: continue
            val record = runCatching { JSONObject(rawRecord as String) }.getOrNull() ?: continue
            val safeName = record.optString("filename")
            val modelsDir = record.optString("modelsDir")
            if (safeName.isBlank() || modelsDir.isBlank()) {
                removeInAppDownload(downloadId)
                continue
            }
            manager.query(DownloadManager.Query().setFilterById(downloadId))?.use { cursor ->
                if (!cursor.moveToFirst()) {
                    removeInAppDownload(downloadId)
                    return@use
                }
                val status = cursor.getInt(cursor.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS))
                val downloaded = cursor.getLong(cursor.getColumnIndexOrThrow(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR))
                val total = cursor.getLong(cursor.getColumnIndexOrThrow(DownloadManager.COLUMN_TOTAL_SIZE_BYTES))
                when (status) {
                    DownloadManager.STATUS_SUCCESSFUL ->
                        finalizeInAppDownload(downloadId, safeName, modelsDir, downloaded, total)
                    DownloadManager.STATUS_FAILED -> {
                        removeInAppDownload(downloadId)
                        emitProgress(safeName, downloaded, total, 0.0, "Download failed")
                    }
                    else -> {
                        val statusText = when (status) {
                            DownloadManager.STATUS_PAUSED -> "Paused"
                            DownloadManager.STATUS_PENDING -> "Pending"
                            else -> "Downloading..."
                        }
                        activeList.add(mapOf(
                            "downloadId" to downloadId,
                            "filename" to safeName,
                            "downloaded" to downloaded,
                            "total" to total,
                            "status" to statusText,
                        ))
                        monitorInAppDownload(downloadId, safeName, modelsDir)
                    }
                }
            }
        }
        return activeList
    }

    private fun openModelPicker() {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        startActivityForResult(intent, importRequestCode)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == folderRequestCode) {
            handleFolderResult(resultCode, data)
            return
        }
        if (requestCode != importRequestCode) return

        if (resultCode != RESULT_OK || data?.data == null) {
            finishImportSuccess(mapOf("cancelled" to true))
            return
        }

        val uri = data.data!!
        try {
            contentResolver.takePersistableUriPermission(
                uri,
                data.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION
            )
        } catch (_: Exception) {
            // Some providers do not allow persistable grants; the one-shot grant is enough here.
        }

        val filename = displayNameFor(uri)
        val lower = filename.lowercase()
        if (!lower.endsWith(".gguf") && !lower.endsWith(".litertlm") && !lower.endsWith(".safetensors")) {
            finishImportError(
                "UNSUPPORTED_MODEL",
                "Only .gguf, .litertlm, and .safetensors files can be imported."
            )
            return
        }

        val size = sizeFor(uri)
        if (size <= 0L) {
            finishImportError("EMPTY_MODEL", "The selected file is empty or unreadable.")
            return
        }

        val modelsDir = pendingModelsDir
        if (modelsDir.isNullOrBlank()) {
            finishImportError("INVALID_DIR", "Models directory is missing.")
            return
        }

        val destination = File(modelsDir, sanitizeFilename(filename))
        if (destination.exists()) {
            AlertDialog.Builder(this)
                .setTitle("Model already imported")
                .setMessage("${destination.name} already exists in app storage. Replace it?")
                .setNegativeButton("Cancel") { _, _ ->
                    finishImportSuccess(mapOf("cancelled" to true))
                }
                .setPositiveButton("Replace") { _, _ ->
                    copyUriToModel(uri, destination, size, true)
                }
                .show()
        } else {
            copyUriToModel(uri, destination, size, false)
        }
    }

    private fun handleFolderResult(resultCode: Int, data: Intent?) {
        val result = pendingFolderResult ?: return
        pendingFolderResult = null
        val treeUri = data?.data
        if (resultCode != RESULT_OK || treeUri == null) {
            result.success(mapOf("cancelled" to true))
            return
        }
        try {
            contentResolver.takePersistableUriPermission(
                treeUri, Intent.FLAG_GRANT_READ_URI_PERMISSION
            )
        } catch (_: Exception) {
            // The one-shot grant is enough for this session.
        }
        thread(name = "scan-model-folder") {
            try {
                val files = scanModelTree(treeUri)
                mainHandler.post {
                    result.success(mapOf("cancelled" to false, "files" to files))
                }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("SCAN_FAILED", e.message ?: e.toString(), null)
                }
            }
        }
    }

    /** Model files (.gguf, .litertlm, .safetensors) in a picked folder and
     *  up to three levels of subfolders. */
    private fun scanModelTree(treeUri: Uri): List<Map<String, Any>> {
        val found = mutableListOf<Map<String, Any>>()
        val columns = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE
        )
        fun walk(docId: String, depth: Int) {
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, docId)
            contentResolver.query(children, columns, null, null, null)?.use { c ->
                while (c.moveToNext()) {
                    val id = c.getString(0) ?: continue
                    val name = c.getString(1) ?: continue
                    val mime = c.getString(2)
                    if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                        if (depth < 3) walk(id, depth + 1)
                        continue
                    }
                    val lower = name.lowercase()
                    if (!lower.endsWith(".gguf") && !lower.endsWith(".litertlm") &&
                        !lower.endsWith(".safetensors")
                    ) continue
                    val size = if (c.isNull(3)) 0L else c.getLong(3)
                    if (size <= 0L) continue
                    found.add(
                        mapOf(
                            "uri" to DocumentsContract.buildDocumentUriUsingTree(treeUri, id).toString(),
                            "name" to name,
                            "size" to size
                        )
                    )
                }
            }
        }
        walk(DocumentsContract.getTreeDocumentId(treeUri), 0)
        return found.sortedBy { (it["name"] as String).lowercase() }
    }

    private fun copyUriToModel(uri: Uri, destination: File, totalBytes: Long, replacing: Boolean) {
        emitProgress(destination.name, 0L, totalBytes, 0.0, "Copying to app storage...")
        thread(name = "model-import-${destination.name}") {
            val partFile = File(destination.parentFile, "${destination.name}.part")
            val startedAt = System.currentTimeMillis()
            var copied = 0L
            try {
                destination.parentFile?.mkdirs()
                if (partFile.exists()) partFile.delete()

                contentResolver.openInputStream(uri).use { input ->
                    if (input == null) {
                        throw IllegalStateException("Unable to open selected file.")
                    }
                    partFile.outputStream().use { output ->
                        val buffer = ByteArray(1024 * 1024)
                        while (true) {
                            val read = input.read(buffer)
                            if (read <= 0) break
                            output.write(buffer, 0, read)
                            copied += read
                            val elapsedSeconds =
                                (System.currentTimeMillis() - startedAt).coerceAtLeast(1) / 1000.0
                            emitProgress(
                                destination.name,
                                copied,
                                totalBytes,
                                copied / elapsedSeconds,
                                "Copying to app storage..."
                            )
                        }
                    }
                }

                if (replacing && destination.exists()) destination.delete()
                if (!partFile.renameTo(destination)) {
                    throw IllegalStateException("Unable to finalize imported model.")
                }
                emitProgress(destination.name, totalBytes, totalBytes, 0.0, "Import complete")
                finishImportSuccess(
                    mapOf(
                        "cancelled" to false,
                        "filename" to destination.name,
                        "bytes" to totalBytes,
                        "replaced" to replacing
                    )
                )
            } catch (e: Exception) {
                if (partFile.exists()) partFile.delete()
                finishImportError("IMPORT_FAILED", e.message ?: e.toString())
            }
        }
    }

    /**
     * Copies an in-app model file to the public Downloads folder, reporting
     * progress as "save:<name>". MediaStore on Android 10+ (no permission
     * needed); direct file write on Android 9.
     */
    private fun saveFileToDownloads(source: File, displayName: String): String {
        if (!source.exists()) throw IllegalStateException("File not found: ${source.name}")
        val key = "save:$displayName"
        val total = source.length()
        val started = System.nanoTime()
        var lastEmit = 0L

        fun copy(input: java.io.InputStream, output: java.io.OutputStream) {
            val buffer = ByteArray(1 shl 20)
            var copied = 0L
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                output.write(buffer, 0, read)
                copied += read
                val now = System.nanoTime()
                if (now - lastEmit > 250_000_000L) {
                    lastEmit = now
                    val secs = (now - started) / 1e9
                    emitProgress(key, copied, total, if (secs > 0) copied / secs else 0.0,
                        "Saving to Downloads...")
                }
            }
        }

        emitProgress(key, 0, total, 0.0, "Saving to Downloads...")
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.Q) {
            val values = android.content.ContentValues().apply {
                put(android.provider.MediaStore.Downloads.DISPLAY_NAME, displayName)
                put(android.provider.MediaStore.Downloads.MIME_TYPE, "application/octet-stream")
                put(android.provider.MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                put(android.provider.MediaStore.Downloads.IS_PENDING, 1)
            }
            val resolver = contentResolver
            val uri = resolver.insert(android.provider.MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("Couldn't create the file in Downloads")
            try {
                resolver.openOutputStream(uri)?.use { out ->
                    source.inputStream().use { input -> copy(input, out) }
                } ?: throw IllegalStateException("Couldn't open the Downloads file")
                values.clear()
                values.put(android.provider.MediaStore.Downloads.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
            } catch (e: Exception) {
                resolver.delete(uri, null, null)
                throw e
            }
        } else {
            @Suppress("DEPRECATION")
            val dir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            dir.mkdirs()
            File(dir, displayName).outputStream().use { out ->
                source.inputStream().use { input -> copy(input, out) }
            }
        }
        emitProgress(key, total, total, 0.0, "Saved to Downloads")
        return displayName
    }

    /**
     * Copies a guest file to the public Downloads/PrivateLM folder so
     * the user can open it from the file manager, and returns a map
     * the agent's guestShare tool reads: the phone path, size, file
     * name, and the MediaStore content URI the chat's Share button
     * uses. On failure the map carries an "error" string instead.
     * MediaStore on Android 10+ (no permission needed); direct file
     * write on Android 9. Same pattern as [saveFileToDownloads].
     */
    private fun shareGuestFile(guestPath: String): Map<String, Any> {
        val source = GuestSession.resolveGuestPath(this, guestPath)
            ?: return mapOf(
                "error" to "guestShare failed: path escapes the guest ($guestPath)")
        if (!source.isFile) {
            return mapOf("error" to "guestShare failed: not found ($guestPath)")
        }
        val size = source.length()
        return try {
            val (actualName, uriString) =
                copyToDownloadsPrivateLM(source, source.name)
            @Suppress("DEPRECATION")
            val phonePath = File(
                Environment.getExternalStorageDirectory(),
                "Download/PrivateLM/$actualName").path
            mapOf(
                "phonePath" to phonePath,
                "size" to size,
                "name" to actualName,
                "uri" to (uriString ?: ""),
            )
        } catch (e: Exception) {
            mapOf("error" to "guestShare failed: ${e.message ?: e.toString()}")
        }
    }

    /**
     * Writes [source] into Downloads/PrivateLM and returns the actual
     * file name the system stored (MediaStore may rename a duplicate)
     * plus the content URI, or null for the URI on Android 9.
     */
    private fun copyToDownloadsPrivateLM(
        source: File,
        displayName: String,
    ): Pair<String, String?> {
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.Q) {
            val values = android.content.ContentValues().apply {
                put(android.provider.MediaStore.Downloads.DISPLAY_NAME, displayName)
                put(android.provider.MediaStore.Downloads.MIME_TYPE, mimeTypeFor(displayName))
                put(
                    android.provider.MediaStore.Downloads.RELATIVE_PATH,
                    "${Environment.DIRECTORY_DOWNLOADS}/PrivateLM")
                put(android.provider.MediaStore.Downloads.IS_PENDING, 1)
            }
            val resolver = contentResolver
            val uri = resolver.insert(
                android.provider.MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("Couldn't create the file in Downloads")
            try {
                resolver.openOutputStream(uri)?.use { out ->
                    source.inputStream().use { input -> input.copyTo(out) }
                } ?: throw IllegalStateException("Couldn't open the Downloads file")
                values.clear()
                values.put(android.provider.MediaStore.Downloads.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
            } catch (e: Exception) {
                resolver.delete(uri, null, null)
                throw e
            }
            val actualName = resolver.query(
                uri,
                arrayOf(android.provider.MediaStore.Downloads.DISPLAY_NAME),
                null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0) else displayName
            } ?: displayName
            return actualName to uri.toString()
        } else {
            @Suppress("DEPRECATION")
            val dir = File(
                Environment.getExternalStoragePublicDirectory(
                    Environment.DIRECTORY_DOWNLOADS), "PrivateLM")
            dir.mkdirs()
            File(dir, displayName).outputStream().use { out ->
                source.inputStream().use { input -> input.copyTo(out) }
            }
            return displayName to null
        }
    }

    private fun mimeTypeFor(fileName: String): String {
        return when (fileName.substringAfterLast('.', "").lowercase()) {
            "md", "txt", "log", "csv", "json", "xml", "yaml", "yml" ->
                "text/plain"
            "docx" ->
                "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
            "pdf" -> "application/pdf"
            "png" -> "image/png"
            "jpg", "jpeg" -> "image/jpeg"
            else -> "application/octet-stream"
        }
    }

    private fun emitProgress(
        filename: String,
        copiedBytes: Long,
        totalBytes: Long,
        bytesPerSecond: Double,
        status: String,
    ) {
        mainHandler.post {
            importChannel?.invokeMethod(
                "importProgress",
                mapOf(
                    "filename" to filename,
                    "copiedBytes" to copiedBytes,
                    "totalBytes" to totalBytes,
                    "bytesPerSecond" to bytesPerSecond,
                    "status" to status
                )
            )
        }
    }

    private fun finishImportSuccess(payload: Map<String, Any?>) {
        mainHandler.post {
            pendingImportResult?.success(payload)
            pendingImportResult = null
            pendingModelsDir = null
        }
    }

    private fun finishImportError(code: String, message: String) {
        mainHandler.post {
            pendingImportResult?.error(code, message, null)
            pendingImportResult = null
            pendingModelsDir = null
        }
    }

    private fun displayNameFor(uri: Uri): String {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (index >= 0) {
                        val value = cursor.getString(index)
                        if (!value.isNullOrBlank()) return value
                    }
                }
            }
        return uri.lastPathSegment?.substringAfterLast('/') ?: "model.gguf"
    }

    private fun sizeFor(uri: Uri): Long {
        contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)
            ?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (index >= 0) return cursor.getLong(index)
                }
            }
        return -1L
    }

    private fun sanitizeFilename(filename: String): String {
        return filename.replace(Regex("""[\\/:*?"<>|]"""), "_")
    }
}
