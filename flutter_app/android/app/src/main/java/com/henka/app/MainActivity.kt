package com.henka.app

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.SoundPool
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.FileProvider
import androidx.documentfile.provider.DocumentFile
import com.henka.app.convert.MediaEngineSupport
import com.henka.app.convert.PlatformEngine
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException

/**
 * Flutter host activity and the Android side of the `henka/platform` MethodChannel.
 *
 * Responsibilities:
 *  - SAF picking, staging into the private cache, saving, directory publishing, sharing/opening.
 *  - Hosting FFmpegKit, WebView print and HEIC platform engines (through [PlatformEngine]).
 *  - Reusing the same `libhenka_core.so` JNI exports as the original Android app for planning
 *    and validation inside platform-engine jobs.
 */
class MainActivity : FlutterFragmentActivity() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val mainHandler = Handler(Looper.getMainLooper())
    private lateinit var platformEngine: PlatformEngine

    private var pendingPick: PendingPick? = null
    private var pendingSave: PendingSave? = null
    private var pendingDirectory: PendingDirectory? = null

    // Henka's own short Ogg Vorbis cues, played with low-latency SoundPool on the sonification
    // stream. See licenses/SOUNDS-LICENSE.md and scripts/generate_sounds.py.
    private var soundPool: SoundPool? = null
    private val soundIds = mutableMapOf<Int, Int>()
    private var activeSoundStream = 0
    private var focusRequest: AudioFocusRequest? = null
    private val releaseSoundFocus = Runnable {
        try {
            val audio = applicationContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            focusRequest?.let { audio?.abandonAudioFocusRequest(it) }
        } catch (_: Throwable) {
        }
    }
    private val soundFocusListener = AudioManager.OnAudioFocusChangeListener { change ->
        if (change == AudioManager.AUDIOFOCUS_LOSS || change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) {
            mainHandler.post {
                try {
                    if (activeSoundStream != 0) soundPool?.stop(activeSoundStream)
                } catch (_: Throwable) {
                }
                activeSoundStream = 0
            }
        }
    }

    private lateinit var singlePickLauncher: androidx.activity.result.ActivityResultLauncher<Array<String>>
    private lateinit var multiPickLauncher: androidx.activity.result.ActivityResultLauncher<Array<String>>
    private lateinit var createDocumentLauncher: androidx.activity.result.ActivityResultLauncher<Intent>
    private lateinit var openTreeLauncher: androidx.activity.result.ActivityResultLauncher<Intent>

    private data class PendingPick(val result: MethodChannel.Result, val multiple: Boolean)
    private data class PendingSave(val result: MethodChannel.Result, val sourcePath: String, val suggestedName: String)
    private data class PendingDirectory(val result: MethodChannel.Result, val sourcePath: String, val suggestedName: String)
    private data class PickedInfo(val uri: String, val name: String, val size: Long)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        platformEngine = PlatformEngine(applicationContext)
        registerLaunchers()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ensureSoundsLoaded()
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "henka/platform").setMethodCallHandler { call, result ->
            handleCall(call, result)
        }
    }

    override fun onDestroy() {
        try {
            platformEngine.cancelAll()
        } catch (_: Throwable) {
        }
        try {
            mainHandler.removeCallbacks(releaseSoundFocus)
            soundPool?.release()
        } catch (_: Throwable) {
        }
        soundPool = null
        soundIds.clear()
        scope.cancel()
        super.onDestroy()
    }

    private fun registerLaunchers() {
        singlePickLauncher = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            completePick(if (uri == null) emptyList() else listOf(uri))
        }
        multiPickLauncher = registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
            completePick(uris)
        }
        createDocumentLauncher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { activityResult ->
            handleCreateDocument(activityResult.resultCode, activityResult.data?.data)
        }
        openTreeLauncher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { activityResult ->
            handleOpenTree(activityResult.resultCode, activityResult.data?.data)
        }
    }

    // ---------------------------------------------------------------------------------------------
    // MethodChannel dispatch
    // ---------------------------------------------------------------------------------------------

    private fun handleCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getPaths" -> result.success(mapOf(
                "filesDir" to filesDir.absolutePath,
                "cacheDir" to cacheDir.absolutePath,
            ))
            "getDeviceInfo" -> result.success(mapOf(
                "abis" to Build.SUPPORTED_ABIS.toList(),
                "sdkInt" to Build.VERSION.SDK_INT,
                "mediaPackaged" to MediaEngineSupport.isPackaged,
            ))
            "pickFiles" -> handlePickFiles(call, result)
            "stageInput" -> handleStageInput(call, result)
            "deletePath" -> handleDeletePath(call, result)
            "runPlatformEngine" -> handleRunPlatformEngine(call, result)
            "platformProgress" -> {
                val jobId = call.argument<String>("jobId").orEmpty()
                result.success(platformEngine.progressFor(jobId))
            }
            "cancelPlatformJob" -> {
                val jobId = call.argument<String>("jobId").orEmpty()
                if (jobId.isNotEmpty()) platformEngine.cancel(jobId)
                result.success(null)
            }
            "saveFile" -> handleSaveFile(call, result)
            "saveDirectory" -> handleSaveDirectory(call, result)
            "shareFile" -> handleShareFile(call, result)
            "openFile" -> handleOpenFile(call, result)
            "openSavedUri" -> handleOpenSavedUri(call, result)
            "openUrl" -> handleOpenUrl(call, result)
            "feedback" -> {
                handleFeedback(
                    kind = call.argument<String>("kind").orEmpty(),
                    sound = call.argument<Boolean>("sound") ?: true,
                    haptics = call.argument<Boolean>("haptics") ?: true,
                )
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Bundled sound cues + optional haptics
    // ---------------------------------------------------------------------------------------------

    private fun cueResource(kind: String): Int = when (kind) {
        "select" -> R.raw.henka_select
        "start" -> R.raw.henka_start
        "complete" -> R.raw.henka_complete
        "saved" -> R.raw.henka_saved
        "error" -> R.raw.henka_error
        else -> R.raw.henka_tap
    }

    /** SoundPool routes cues through the phone's sonification volume; respect vibrate/silent mode. */
    @Suppress("DEPRECATION")
    private fun audioAllowed(audio: AudioManager): Boolean {
        if (audio.ringerMode != AudioManager.RINGER_MODE_NORMAL) return false
        if (audio.isStreamMute(AudioManager.STREAM_MUSIC)) return false
        if (audio.getStreamVolume(AudioManager.STREAM_MUSIC) <= 0) return false
        return true
    }

    private fun ensureSoundsLoaded(): SoundPool? {
        soundPool?.let { return it }
        return try {
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
            val pool = SoundPool.Builder()
                .setMaxStreams(2)
                .setAudioAttributes(attrs)
                .build()
            pool.setOnLoadCompleteListener { p, sampleId, status ->
                if (status != 0) {
                    soundIds.entries.removeAll { it.value == sampleId }
                }
            }
            soundPool = pool
            for (kind in listOf("tap", "select", "start", "complete", "saved", "error")) {
                val res = cueResource(kind)
                soundIds[res] = pool.load(applicationContext, res, 1)
            }
            pool
        } catch (_: Throwable) {
            null
        }
    }

    private fun playCue(kind: String) {
        val app = applicationContext
        val audio = app.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        if (!audioAllowed(audio)) return
        val pool = ensureSoundsLoaded() ?: return
        val res = cueResource(kind)
        val sampleId = soundIds[res] ?: return
        if (sampleId == 0) return
        val attrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()
        val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
            .setAudioAttributes(attrs)
            .setWillPauseWhenDucked(false)
            .setOnAudioFocusChangeListener(soundFocusListener, mainHandler)
            .build()
        focusRequest = request
        val granted = audio.requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        if (!granted) return
        // Only one cue plays at a time: a newer cue replaces the previous stream instead of layering.
        if (activeSoundStream != 0) {
            try {
                pool.stop(activeSoundStream)
            } catch (_: Throwable) {
            }
        }
        activeSoundStream = pool.play(sampleId, 0.9f, 0.9f, 1, 0, 1f)
        mainHandler.removeCallbacks(releaseSoundFocus)
        mainHandler.postDelayed(releaseSoundFocus, 900)
    }

    /**
     * Plays one of Henka's bundled cues and/or a light haptic tap. Sound playback independently
     * checks silent/vibrate mode, stream volume and audio focus; haptics are never used as a
     * stand-in for sound.
     */
    private fun handleFeedback(kind: String, sound: Boolean, haptics: Boolean) {
        val app = applicationContext
        if (sound) {
            try {
                playCue(kind)
            } catch (_: Throwable) {
                // Feedback is decorative; ignore missing audio hardware.
            }
        }
        if (haptics) {
            try {
                val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    (app.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
                } else {
                    @Suppress("DEPRECATION")
                    app.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
                }
                if (vibrator != null && vibrator.hasVibrator()) {
                    val prominent = kind == "complete" || kind == "error"
                    val strength = if (prominent) 90 else 45
                    val durationMs = if (prominent) 18L else 9L
                    vibrator.vibrate(VibrationEffect.createOneShot(durationMs, strength.coerceIn(1, 255)))
                }
            } catch (_: Throwable) {
                // Haptics are optional and vary by device.
            }
        }
    }

    // ---------------------------------------------------------------------------------------------
    // SAF picking and staging
    // ---------------------------------------------------------------------------------------------

    private fun handlePickFiles(call: MethodCall, result: MethodChannel.Result) {
        if (pendingPick != null) {
            result.error("PICKER_BUSY", "A file picker is already open.", null)
            return
        }
        val rawMimes = call.argument<List<String>>("mimes").orEmpty().filter { it.isNotBlank() }
        val mimes = if (rawMimes.isEmpty()) arrayOf("*/*") else rawMimes.toTypedArray()
        val multiple = call.argument<Boolean>("multiple") ?: true
        pendingPick = PendingPick(result, multiple)
        try {
            if (multiple) {
                multiPickLauncher.launch(mimes)
            } else {
                singlePickLauncher.launch(mimes)
            }
        } catch (t: Throwable) {
            pendingPick = null
            result.error("PICKER_UNAVAILABLE", "No Android file picker is available on this device.", null)
        }
    }

    private fun completePick(uris: List<Uri>) {
        val pending = pendingPick ?: return
        pendingPick = null
        try {
            if (uris.isEmpty()) {
                pending.result.success(emptyList<Map<String, Any>>())
                return
            }
            val selected = if (pending.multiple) uris else uris.take(1)
            val out = ArrayList<Map<String, Any>>(selected.size)
            for (uri in selected) {
                try {
                    contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                } catch (_: Throwable) {
                    // Some providers only grant a temporary read permission for this session.
                }
                val info = describeUri(uri)
                out.add(mapOf("uri" to info.uri, "name" to info.name, "size" to info.size))
            }
            pending.result.success(out)
        } catch (t: Throwable) {
            pending.result.error("PICK_FAILED", "Could not read the selected file's details: ${t.message ?: t.javaClass.simpleName}", null)
        }
    }

    private fun describeUri(uri: Uri): PickedInfo {
        var name = uri.lastPathSegment?.substringAfterLast('/').orEmpty().ifBlank { "file" }
        var size = 0L
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIndex >= 0) {
                        val queried = cursor.getString(nameIndex)
                        if (!queried.isNullOrBlank()) name = queried
                    }
                    val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) size = cursor.getLong(sizeIndex)
                }
            }
        } catch (_: Throwable) {
            // Metadata is best-effort; the copy step re-detects content and reports real errors.
        }
        return PickedInfo(uri.toString(), name, size.coerceAtLeast(0L))
    }

    private fun handleStageInput(call: MethodCall, result: MethodChannel.Result) {
        val uriText = call.argument<String>("uri").orEmpty()
        val displayName = call.argument<String>("name").orEmpty().ifBlank { "input.bin" }
        if (uriText.isBlank()) {
            result.error("INPUT_READ_FAILED", "No file was selected.", null)
            return
        }
        scope.launch {
            try {
                val staged = withContext(Dispatchers.IO) {
                    val inputsDir = File(cacheDir, "henka/inputs")
                    if (!inputsDir.exists() && !inputsDir.mkdirs()) throw IOException("Could not create the private staging folder.")
                    val safeName = sanitizeLocalName(displayName, "input.bin")
                    val destination = File(inputsDir, "${System.nanoTime()}-$safeName")
                    copyUriToFile(Uri.parse(uriText), destination)
                    destination
                }
                post { result.success(mapOf("path" to staged.absolutePath, "size" to staged.length())) }
            } catch (t: Throwable) {
                post {
                    val code = when (t) {
                        is SecurityException -> "INPUT_PERMISSION"
                        is IOException -> "INPUT_READ_FAILED"
                        else -> "INPUT_STAGE_FAILED"
                    }
                    val message = when (t) {
                        is SecurityException -> "Henka can no longer read the selected file. Please pick it again."
                        is IOException -> t.message ?: "Could not read the selected file into Henka's private cache."
                        else -> "Could not stage the selected file: ${t.message ?: t.javaClass.simpleName}"
                    }
                    result.error(code, message, null)
                }
            }
        }
    }

    private fun copyUriToFile(uri: Uri, destination: File) {
        val input = try {
            contentResolver.openInputStream(uri)
        } catch (e: SecurityException) {
            throw IOException("Henka can no longer read the selected file. Please pick it again.", e)
        } catch (e: IOException) {
            throw IOException("Could not open the selected file: ${e.message ?: "read error"}", e)
        } ?: throw IOException("Could not open the selected file. It may have been moved or deleted.")
        try {
            FileOutputStream(destination).use { out ->
                input.use { stream ->
                    val buffer = ByteArray(128 * 1024)
                    while (true) {
                        val read = stream.read(buffer)
                        if (read < 0) break
                        if (read > 0) out.write(buffer, 0, read)
                    }
                }
            }
        } catch (e: SecurityException) {
            destination.delete()
            throw IOException("Henka can no longer read the selected file. Please pick it again.", e)
        } catch (e: IOException) {
            destination.delete()
            throw IOException("Could not read the selected file into Henka's private cache: ${e.message ?: "read error"}", e)
        }
    }

    private fun handleDeletePath(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path").orEmpty()
        if (path.isBlank() || !isInsidePrivateCache(path)) {
            result.success(false)
            return
        }
        scope.launch {
            val deleted = withContext(Dispatchers.IO) {
                try {
                    val file = File(path).canonicalFile
                    if (!isInsidePrivateCache(file.path)) return@withContext false
                    when {
                        file.isDirectory -> file.deleteRecursively()
                        file.exists() -> file.delete()
                        else -> true
                    }
                } catch (_: Throwable) {
                    false
                }
            }
            post { result.success(deleted) }
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Platform engines
    // ---------------------------------------------------------------------------------------------

    private fun handleRunPlatformEngine(call: MethodCall, result: MethodChannel.Result) {
        val jobId = call.argument<String>("jobId").orEmpty()
        val requestJson = call.argument<String>("requestJson").orEmpty()
        val outputPath = call.argument<String>("outputPath").orEmpty()
        val outputName = call.argument<String>("outputName").orEmpty()
        if (jobId.isBlank() || requestJson.isBlank() || outputPath.isBlank()) {
            result.error("INVALID_REQUEST", "Conversion request is missing jobId, requestJson or outputPath.", null)
            return
        }
        if (!isInsidePrivateCache(outputPath)) {
            result.error("INVALID_REQUEST", "Output path must stay inside Henka's private cache.", null)
            return
        }
        try {
            platformEngine.run(jobId, requestJson, outputPath, outputName) { payload ->
                post { result.success(payload) }
            }
        } catch (t: Throwable) {
            result.error("PLATFORM_ENGINE_FAILED", "Could not start this conversion: ${t.message ?: t.javaClass.simpleName}", null)
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Saving outputs through SAF
    // ---------------------------------------------------------------------------------------------

    private fun handleSaveFile(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path").orEmpty()
        val suggestedName = call.argument<String>("suggestedName").orEmpty().ifBlank { "converted" }
        val mime = call.argument<String>("mime").orEmpty().ifBlank { "application/octet-stream" }
        val source = File(path)
        if (path.isBlank() || !isInsidePrivateCache(path) || !source.isFile) {
            result.error("OUTPUT_MISSING", "The temporary output is no longer available. Convert again.", null)
            return
        }
        if (pendingSave != null) {
            result.error("SAVE_BUSY", "A save dialog is already open.", null)
            return
        }
        val safeName = sanitizeDisplayName(suggestedName, "converted")
        pendingSave = PendingSave(result, path, safeName)
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = mime
            putExtra(Intent.EXTRA_TITLE, safeName)
        }
        try {
            createDocumentLauncher.launch(intent)
        } catch (t: Throwable) {
            pendingSave = null
            result.error("SAVE_UNAVAILABLE", "No Android file saver is available on this device.", null)
        }
    }

    private fun handleCreateDocument(resultCode: Int, uri: Uri?) {
        val pending = pendingSave ?: return
        pendingSave = null
        if (resultCode != Activity.RESULT_OK || uri == null) {
            pending.result.success(null)
            return
        }
        try {
            contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        } catch (_: Throwable) {
        }
        scope.launch {
            try {
                withContext(Dispatchers.IO) {
                    val source = File(pending.sourcePath)
                    if (!source.isFile) throw IOException("The temporary output is no longer available. Convert again.")
                    val output = try {
                        contentResolver.openOutputStream(uri, "wt") ?: contentResolver.openOutputStream(uri, "w")
                    } catch (e: SecurityException) {
                        throw IOException("Henka no longer has permission to write to the chosen destination. Pick the destination again.", e)
                    } ?: throw IOException("Could not open the chosen destination for writing.")
                    output.use { out ->
                        FileInputStream(source).use { input ->
                            val buffer = ByteArray(128 * 1024)
                            while (true) {
                                val read = input.read(buffer)
                                if (read < 0) break
                                if (read > 0) out.write(buffer, 0, read)
                            }
                            out.flush()
                        }
                    }
                }
                val savedName = displayNameFor(uri) ?: pending.suggestedName
                post { pending.result.success(mapOf("uri" to uri.toString(), "name" to savedName)) }
            } catch (t: Throwable) {
                post { pending.result.error("SAVE_FAILED", t.message ?: "Could not save the converted file.", null) }
            }
        }
    }

    private fun handleSaveDirectory(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path").orEmpty()
        val suggestedName = call.argument<String>("suggestedName").orEmpty().ifBlank { "extracted" }
        val source = File(path)
        if (path.isBlank() || !isInsidePrivateCache(path) || !source.isDirectory) {
            result.error("OUTPUT_MISSING", "The temporary extraction folder is no longer available. Convert again.", null)
            return
        }
        if (pendingDirectory != null) {
            result.error("SAVE_BUSY", "A folder picker is already open.", null)
            return
        }
        pendingDirectory = PendingDirectory(result, path, sanitizeDisplayName(suggestedName, "extracted"))
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION,
            )
        }
        try {
            openTreeLauncher.launch(intent)
        } catch (t: Throwable) {
            pendingDirectory = null
            result.error("SAVE_UNAVAILABLE", "No Android folder picker is available on this device.", null)
        }
    }

    private fun handleOpenTree(resultCode: Int, treeUri: Uri?) {
        val pending = pendingDirectory ?: return
        pendingDirectory = null
        if (resultCode != Activity.RESULT_OK || treeUri == null) {
            pending.result.success(null)
            return
        }
        try {
            contentResolver.takePersistableUriPermission(
                treeUri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        } catch (_: Throwable) {
        }
        scope.launch {
            try {
                val saved = withContext(Dispatchers.IO) {
                    publishDirectory(treeUri, File(pending.sourcePath), pending.suggestedName)
                }
                post {
                    pending.result.success(mapOf("uri" to saved.first.toString(), "name" to saved.second))
                }
            } catch (t: Throwable) {
                post { pending.result.error("SAVE_FAILED", t.message ?: "Could not save the extracted folder.", null) }
            }
        }
    }

    private fun publishDirectory(treeUri: Uri, sourceDir: File, desiredName: String): Pair<Uri, String> {
        val parent = DocumentFile.fromTreeUri(this, treeUri)
            ?: throw IOException("The chosen destination folder is not accessible.")
        var folder: DocumentFile? = null
        var candidate = desiredName
        for (index in 1..999) {
            candidate = if (index == 1) desiredName else "$desiredName ($index)"
            if (parent.findFile(candidate) == null) {
                val created = parent.createDirectory(candidate)
                if (created != null) {
                    folder = created
                    break
                }
            }
        }
        val target = folder ?: throw IOException("Could not create a new folder at the chosen destination.")
        val total = copyDirectoryContents(sourceDir, target)
        if (total < 0L) throw IOException("Could not copy every extracted file to the chosen destination.")
        return Pair(target.uri, target.name ?: candidate)
    }

    private fun copyDirectoryContents(source: File, target: DocumentFile): Long {
        var total = 0L
        val children = source.listFiles() ?: return 0L
        for (child in children) {
            val childName = sanitizeDisplayName(child.name, if (child.isDirectory) "folder" else "file")
            if (child.isDirectory) {
                val sub = target.findFile(childName)?.takeIf { it.isDirectory } ?: target.createDirectory(childName)
                if (sub == null) return -1L
                val nested = copyDirectoryContents(child, sub)
                if (nested < 0L) return -1L
                total += nested
            } else if (child.isFile) {
                val mime = mimeForName(child.name)
                val doc = target.createFile(mime, childName) ?: return -1L
                val output = try {
                    contentResolver.openOutputStream(doc.uri, "wt") ?: contentResolver.openOutputStream(doc.uri, "w")
                } catch (e: SecurityException) {
                    throw IOException("Henka no longer has permission to write to the chosen destination.", e)
                } ?: return -1L
                output.use { out ->
                    FileInputStream(child).use { input ->
                        val buffer = ByteArray(128 * 1024)
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) break
                            if (read > 0) out.write(buffer, 0, read)
                        }
                        out.flush()
                    }
                }
                total += child.length()
            }
        }
        return total
    }

    private fun mimeForName(name: String): String {
        val ext = name.substringAfterLast('.', "").lowercase()
        if (ext.isEmpty()) return "application/octet-stream"
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "application/octet-stream"
    }

    private fun displayNameFor(uri: Uri): String? {
        return try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0)?.takeIf { it.isNotBlank() } else null
            }
        } catch (_: Throwable) {
            null
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Sharing and opening results
    // ---------------------------------------------------------------------------------------------

    private fun handleShareFile(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path").orEmpty()
        val mime = call.argument<String>("mime").orEmpty().ifBlank { "*/*" }
        val title = call.argument<String>("title").orEmpty().ifBlank { "Share file" }
        val file = File(path)
        if (path.isBlank() || !isInsidePrivateCache(path) || !file.isFile) {
            result.success(false)
            return
        }
        try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val send = Intent(Intent.ACTION_SEND).apply {
                type = mime
                putExtra(Intent.EXTRA_STREAM, uri)
                clipData = ClipData.newUri(contentResolver, file.name, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(Intent.createChooser(send, title))
            result.success(true)
        } catch (_: ActivityNotFoundException) {
            result.success(false)
        } catch (_: Throwable) {
            result.success(false)
        }
    }

    private fun handleOpenFile(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path").orEmpty()
        val mime = call.argument<String>("mime").orEmpty().ifBlank { "*/*" }
        val file = File(path)
        if (path.isBlank() || !isInsidePrivateCache(path) || !file.isFile) {
            result.success(false)
            return
        }
        try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val view = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, mime)
                clipData = ClipData.newUri(contentResolver, file.name, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(view)
            result.success(true)
        } catch (_: Throwable) {
            result.success(false)
        }
    }

    private fun handleOpenSavedUri(call: MethodCall, result: MethodChannel.Result) {
        val uriText = call.argument<String>("uri").orEmpty()
        val mime = call.argument<String>("mime").orEmpty().ifBlank { "*/*" }
        if (uriText.isBlank()) {
            result.success(false)
            return
        }
        val uri = Uri.parse(uriText)
        try {
            contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        } catch (_: Throwable) {
        }
        try {
            val view = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, mime)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(view)
            result.success(true)
        } catch (_: Throwable) {
            result.success(false)
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Opening vetted HTTPS links (update download / release notes) in the browser
    // ---------------------------------------------------------------------------------------------

    private fun handleOpenUrl(call: MethodCall, result: MethodChannel.Result) {
        val raw = call.argument<String>("url").orEmpty().trim()
        val uri = try {
            Uri.parse(raw)
        } catch (_: Throwable) {
            null
        }
        if (uri == null || uri.scheme != "https" || uri.host.isNullOrBlank()) {
            result.error("INVALID_URL", "Only HTTPS links can be opened.", null)
            return
        }
        try {
            val intent = Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
            result.success(true)
        } catch (t: Throwable) {
            result.error("NO_BROWSER", "No browser is available to open this link.", null)
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Small helpers
    // ---------------------------------------------------------------------------------------------

    private fun isInsidePrivateCache(path: String): Boolean {
        if (path.isBlank()) return false
        return try {
            val root = File(cacheDir, "henka").canonicalFile
            val file = File(path).canonicalFile
            file.path == root.path || file.path.startsWith(root.path + File.separator)
        } catch (_: Throwable) {
            false
        }
    }

    private fun sanitizeLocalName(name: String, fallback: String): String {
        val leaf = name.split('/', '\\').lastOrNull().orEmpty()
        val cleaned = leaf.map { ch -> if (ch.isLetterOrDigit() && ch.code < 128 || ch == '.' || ch == '_' || ch == '-') ch else '_' }
            .joinToString("")
            .trim('.', '_', '-')
            .takeLast(90)
        return cleaned.ifBlank { fallback }
    }

    private fun sanitizeDisplayName(name: String, fallback: String): String {
        val leaf = name.split('/', '\\').lastOrNull().orEmpty()
            .replace(Regex("[\\u0000-\\u001F\\u007F]"), "_")
            .trim()
            .take(120)
        return leaf.ifBlank { fallback }
    }

    private fun post(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) block() else mainHandler.post(block)
    }
}
