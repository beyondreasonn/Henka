package com.henka.app.convert

import android.content.Context
import android.graphics.Bitmap
import android.os.Build
import com.arthenica.ffmpegkit.FFmpegKit
import com.arthenica.ffmpegkit.FFmpegSession
import com.arthenica.ffmpegkit.FFmpegSessionCompleteCallback
import com.arthenica.ffmpegkit.FFprobeKit
import com.arthenica.ffmpegkit.LogCallback
import com.arthenica.ffmpegkit.ReturnCode
import com.arthenica.ffmpegkit.StatisticsCallback
import com.henka.app.model.ConvertOutcome
import com.henka.app.model.ConvertSettings
import com.henka.app.model.buildConvertRequestJson
import com.henka.app.model.buildPlanRequestJson
import com.henka.app.nativebridge.NativeCore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.Collections
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** Error raised by a platform helper; mirrors the original Android engine's failure shape. */
class EngineFailure(val code: String, message: String, val warnings: List<String> = emptyList()) : Exception(message)

private data class EngineResult(
    val bytes: Long,
    val validation: String,
    val warnings: List<String>,
    val engine: String,
)

private data class ProgressSnapshot(val percent: Int, val stage: String, val active: Boolean)

/**
 * Hosts the Android-only helpers used by async platform-engine jobs: FFmpegKit for media and
 * lossy WebP, Android WebView print for PDF and ImageDecoder for HEIC. Rust still performs all
 * format detection/planning (through JNI), validates every output and owns pure-Rust targets.
 */
class PlatformEngine(private val context: Context) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val workRoot = File(context.cacheDir, "henka")
    private val cancelledJobs = ConcurrentHashMap.newKeySet<String>()
    private val activeJobs = ConcurrentHashMap.newKeySet<String>()
    private val activeSessions = ConcurrentHashMap<String, Long>()
    private val progress = ConcurrentHashMap<String, ProgressSnapshot>()

    private companion object {
        const val MAX_HTML_BYTES = 24L * 1024L * 1024L
    }

    fun progressFor(jobId: String): Map<String, Any> {
        val snapshot = progress[jobId] ?: ProgressSnapshot(0, "Working", true)
        return mapOf(
            "percent" to snapshot.percent,
            "stage" to snapshot.stage,
            "active" to snapshot.active,
        )
    }

    fun cancel(jobId: String) {
        cancelledJobs.add(jobId)
        try {
            NativeCore.cancel(jobId)
        } catch (_: Throwable) {
        }
        activeSessions[jobId]?.let { sessionId ->
            try {
                FFmpegKit.cancel(sessionId)
            } catch (_: Throwable) {
            }
        }
    }

    fun cancelAll() {
        for (id in activeJobs) cancel(id)
    }

    private fun update(jobId: String, percent: Int, stage: String, active: Boolean = true) {
        progress[jobId] = ProgressSnapshot(percent.coerceIn(0, 99), stage, active)
    }

    private fun checkCancelled(jobId: String) {
        if (cancelledJobs.contains(jobId)) throw EngineFailure("CANCELLED", "Conversion was cancelled.")
    }

    private fun success(result: EngineResult): Map<String, Any?> = mapOf(
        "success" to true,
        "engine" to result.engine,
        "validation" to result.validation,
        "warnings" to result.warnings.distinct(),
        "outputBytes" to result.bytes,
    )

    private fun failure(code: String, message: String, warnings: List<String> = emptyList()): Map<String, Any?> = mapOf(
        "success" to false,
        "warnings" to warnings.distinct(),
        "error" to mapOf("code" to code, "message" to message),
    )

    /**
     * Starts a platform job on an IO coroutine. The completion callback fires on an IO thread;
     * MainActivity reposts it to the Android main looper before answering the MethodChannel.
     */
    fun run(
        jobId: String,
        requestJson: String,
        outputPath: String,
        outputName: String,
        onDone: (Map<String, Any?>) -> Unit,
    ) {
        if (!activeJobs.add(jobId)) {
            onDone(failure("JOB_BUSY", "A conversion with this job id is already running."))
            return
        }
        cancelledJobs.remove(jobId)
        progress[jobId] = ProgressSnapshot(1, "Starting", true)
        scope.launch {
            var result: Map<String, Any?>
            try {
                result = execute(jobId, requestJson, outputPath, outputName)
            } catch (e: EngineFailure) {
                result = if (e.code == "CANCELLED" || cancelledJobs.contains(jobId)) {
                    failure("CANCELLED", "Conversion was cancelled.", e.warnings)
                } else {
                    failure(e.code, e.message ?: "Conversion failed.", e.warnings)
                }
            } catch (e: CancellationException) {
                result = failure("CANCELLED", "Conversion was cancelled.")
            } catch (oom: OutOfMemoryError) {
                result = failure("OUT_OF_MEMORY", "The device ran out of memory while converting this file.")
            } catch (t: Throwable) {
                result = if (t is LinkageError || t is ExceptionInInitializerError) {
                    failure(
                        "FFMPEG_UNAVAILABLE",
                        "FFmpegKit could not be loaded on this device, so this audio/video conversion is unavailable. ${t.message ?: ""}".trim(),
                    )
                } else if (cancelledJobs.contains(jobId)) {
                    failure("CANCELLED", "Conversion was cancelled.")
                } else {
                    failure("UNEXPECTED_ERROR", "Unexpected error: ${t.message ?: t.javaClass.simpleName}")
                }
            } finally {
                val workDir = File(workRoot, "work/$jobId")
                try {
                    workDir.deleteRecursively()
                } catch (_: Throwable) {
                }
                activeJobs.remove(jobId)
                activeSessions.remove(jobId)
                cancelledJobs.remove(jobId)
                progress[jobId] = ProgressSnapshot(progress[jobId]?.percent ?: 0, "Finished", false)
            }
            onDone(result)
        }
    }

    private suspend fun execute(
        jobId: String,
        requestJson: String,
        outputPath: String,
        outputName: String,
    ): Map<String, Any?> {
        val root = JSONObject(requestJson)
        val inputPath = root.optString("inputPath")
        val inputFormat = root.optString("inputFormat")
        val outputFormat = root.optString("outputFormat")
        val displayName = root.optString("displayName", "file")
        val animated = root.optBoolean("animated", false)
        val pages = root.optInt("pages", 1).coerceAtLeast(1)
        val operation = root.optString("operation").ifEmpty { null }
        val settings = ConvertSettings.fromJson(root.optJSONObject("settings"))
        val lossless = settings.lossless ?: false

        val plan = NativeCore.plan(buildPlanRequestJson(inputFormat, outputFormat, animated, lossless, pages, operation))
            ?: throw EngineFailure("PLAN_FAILED", "Henka could not plan this conversion.")
        if (!plan.supported) {
            throw EngineFailure("UNSUPPORTED_CONVERSION", plan.reason.ifBlank { "This conversion is not supported." })
        }
        val warnings = ArrayList<String>()
        plan.limitations.forEach { if (!warnings.contains(it)) warnings.add(it) }
        val output = File(outputPath)
        output.parentFile?.mkdirs()

        val result: EngineResult = when (plan.engine) {
            "webview" -> runWebView(jobId, inputPath, inputFormat, outputPath, outputName, settings, warnings)
            "media" -> runMedia(jobId, requestJson, inputPath, outputFormat, outputName, warnings)
            "platform" -> runHeic(jobId, root, settings, inputPath, outputPath, outputName, displayName, outputFormat, warnings)
            "rust" -> runRustFallback(jobId, requestJson, outputFormat, outputName, warnings)
            else -> throw EngineFailure("WRONG_ENGINE", "No platform execution engine is available for this conversion.")
        }
        return success(result)
    }

    // ---------------------------------------------------------------------------------------------
    // Rust fallback (normally Dart calls Rust directly, but keeping this path makes JNI complete)
    // ---------------------------------------------------------------------------------------------

    private suspend fun runRustFallback(
        jobId: String,
        requestJson: String,
        outputFormat: String,
        outputName: String,
        warnings: List<String>,
    ): EngineResult {
        val outcome = runNativeConvert(jobId, requestJson)
        if (!outcome.success) {
            val err = outcome.error
            throw EngineFailure(err?.code ?: "CONVERT_FAILED", err?.message ?: "Conversion failed.", outcome.warnings)
        }
        val outputPath = JSONObject(requestJson).optString("outputPath")
        val file = File(outputPath)
        if (!file.isFile || file.length() <= 0L) {
            throw EngineFailure("VALIDATION_FAILED", "The engine reported success but produced no output file.")
        }
        return EngineResult(file.length(), outcome.validation, (warnings + outcome.warnings).distinct(), "rust")
    }

    private suspend fun runNativeConvert(jobId: String, requestJson: String): ConvertOutcome = coroutineScope {
        val deferred = async(Dispatchers.IO) { NativeCore.convert(requestJson) }
        try {
            while (!deferred.isCompleted) {
                if (cancelledJobs.contains(jobId)) NativeCore.cancel(jobId)
                val snapshot = NativeCore.progress(jobId)
                if (snapshot.cancelled) cancelledJobs.add(jobId)
                if (snapshot.active && snapshot.percent > 0) {
                    update(jobId, snapshot.percent, snapshot.stage.ifBlank { "Converting" })
                }
                delay(110)
            }
            deferred.await()
        } catch (cancel: CancellationException) {
            NativeCore.cancel(jobId)
            throw cancel
        }
    }

    // ---------------------------------------------------------------------------------------------
    // WebView PDF
    // ---------------------------------------------------------------------------------------------

    private suspend fun runWebView(
        jobId: String,
        inputPath: String,
        inputFormat: String,
        outputPath: String,
        outputName: String,
        settings: ConvertSettings,
        warnings: MutableList<String>,
    ): EngineResult {
        update(jobId, 12, "Preparing document")
        checkCancelled(jobId)
        val workDir = File(workRoot, "work/$jobId")
        workDir.mkdirs()
        val htmlFile: File = when (inputFormat) {
            "md", "txt" -> {
                val prepared = File(workDir, "prepared/document.html")
                prepared.parentFile?.mkdirs()
                val result = NativeCore.prepareHtml(inputPath, inputFormat, File(inputPath).name, prepared.absolutePath)
                if (!result.success) {
                    val err = result.error
                    throw EngineFailure(err?.code ?: "PREPARE_FAILED", err?.message ?: "Could not prepare this document for PDF rendering.")
                }
                result.warnings.forEach { if (!warnings.contains(it)) warnings.add(it) }
                checkCancelled(jobId)
                prepared
            }
            "html" -> File(inputPath)
            else -> throw EngineFailure("UNSUPPORTED_CONVERSION", "Only Markdown, text and HTML can be rendered to PDF.")
        }
        if (htmlFile.length() > MAX_HTML_BYTES) {
            throw EngineFailure(
                "INPUT_TOO_LARGE",
                "This HTML document is larger than ${MAX_HTML_BYTES / (1024 * 1024)} MB, which is too large for WebView PDF rendering.",
            )
        }
        val rawHtml = htmlFile.readText(Charsets.UTF_8).removePrefix("\uFEFF")
        checkCancelled(jobId)
        update(jobId, 30, "Rendering PDF")
        val pages = withContext(Dispatchers.Main) {
            WebViewPdfRenderer.render(context, rawHtml, File(outputPath), settings.pageSize, settings.orientation)
        }
        checkCancelled(jobId)
        update(jobId, 92, "Verifying PDF")
        val output = File(outputPath)
        if (!output.isFile || output.length() <= 0L) {
            throw EngineFailure("VALIDATION_FAILED", "WebView did not produce a PDF file.")
        }
        val validation = NativeCore.validateOutput(outputPath, "pdf", outputName)
        if (!validation.success) {
            val err = validation.error
            throw EngineFailure(err?.code ?: "VALIDATION_FAILED", err?.message ?: "The rendered PDF could not be validated.")
        }
        warnings.add("PDF rendered with $pages page(s) by Android WebView's print engine.")
        return EngineResult(output.length(), validation.validation, warnings.distinct(), "webview")
    }

    // ---------------------------------------------------------------------------------------------
    // FFmpegKit
    // ---------------------------------------------------------------------------------------------

    private suspend fun runMedia(
        jobId: String,
        requestJson: String,
        probeInputPath: String,
        outputFormat: String,
        outputName: String,
        warnings: MutableList<String>,
    ): EngineResult {
        val planned = NativeCore.mediaArguments(requestJson)
        if (!planned.success) {
            val err = planned.error
            throw EngineFailure(err?.code ?: "MEDIA_PLAN_FAILED", err?.message ?: "Could not prepare the media conversion.")
        }
        planned.warnings.forEach { if (!warnings.contains(it)) warnings.add(it) }
        val args = planned.args
        if (args.size < 3) throw EngineFailure("MEDIA_PLAN_FAILED", "FFmpegKit argument plan was empty.")
        val outputPath = args.last()
        checkCancelled(jobId)

        update(jobId, 10, "Reading media info")
        var durationSeconds = 0.0
        try {
            val info = FFprobeKit.getMediaInformation(probeInputPath, 5000)
            durationSeconds = info.mediaInformation?.duration?.toDoubleOrNull() ?: 0.0
        } catch (_: Throwable) {
            durationSeconds = 0.0
        }
        if (!durationSeconds.isFinite() || durationSeconds <= 0.0) durationSeconds = 0.0
        checkCancelled(jobId)
        update(jobId, 15, "Converting media")

        val sessionId = AtomicLong(-1L)
        val lastTimeMs = AtomicReference<Double?>(null)
        val recentLogs = Collections.synchronizedList(ArrayList<String>())
        val completedSession: FFmpegSession = try {
            coroutineScope {
                val deferred = async(Dispatchers.IO) {
                    suspendCancellableCoroutine<FFmpegSession> { cont ->
                        try {
                            val session = FFmpegKit.executeWithArgumentsAsync(
                                args.toTypedArray(),
                                FFmpegSessionCompleteCallback { completed ->
                                    if (cont.isActive) cont.resume(completed)
                                },
                                LogCallback { log ->
                                    val line = log.message?.trim().orEmpty()
                                    if (line.isNotEmpty()) {
                                        synchronized(recentLogs) {
                                            recentLogs.add(line)
                                            while (recentLogs.size > 30) recentLogs.removeAt(0)
                                        }
                                    }
                                },
                                StatisticsCallback { stats ->
                                    lastTimeMs.set(stats.time)
                                },
                            )
                            sessionId.set(session.sessionId)
                            activeSessions[jobId] = session.sessionId
                            cont.invokeOnCancellation {
                                try {
                                    FFmpegKit.cancel(session.sessionId)
                                } catch (_: Throwable) {
                                }
                            }
                            if (cancelledJobs.contains(jobId)) {
                                try {
                                    FFmpegKit.cancel(session.sessionId)
                                } catch (_: Throwable) {
                                }
                            }
                        } catch (t: Throwable) {
                            if (cont.isActive) cont.resumeWithException(t)
                        }
                    }
                }
                try {
                    while (!deferred.isCompleted) {
                        if (cancelledJobs.contains(jobId)) {
                            val id = sessionId.get()
                            if (id > 0) {
                                try {
                                    FFmpegKit.cancel(id)
                                } catch (_: Throwable) {
                                }
                            }
                        }
                        val timeMs = lastTimeMs.get()
                        if (durationSeconds > 0.0 && timeMs != null) {
                            val fraction = (timeMs / (durationSeconds * 1000.0)).coerceIn(0.0, 1.0)
                            update(jobId, (15 + (fraction * 74.0)).toInt(), "Converting media")
                        }
                        delay(150)
                    }
                    deferred.await()
                } catch (cancel: CancellationException) {
                    val id = sessionId.get()
                    if (id > 0) {
                        try {
                            FFmpegKit.cancel(id)
                        } catch (_: Throwable) {
                        }
                    }
                    throw cancel
                }
            }
        } finally {
            activeSessions.remove(jobId)
        }

        if (cancelledJobs.contains(jobId)) throw EngineFailure("CANCELLED", "Conversion was cancelled.")
        val returnCode = completedSession.returnCode
        if (returnCode != null && ReturnCode.isCancel(returnCode)) {
            cancelledJobs.add(jobId)
            throw EngineFailure("CANCELLED", "Conversion was cancelled.")
        }
        if (returnCode == null || !ReturnCode.isSuccess(returnCode)) {
            val tail = synchronized(recentLogs) { recentLogs.takeLast(4) }.joinToString(" | ").takeLast(700)
            val message = "FFmpegKit could not complete this conversion." + if (tail.isNotBlank()) " Last output: $tail" else ""
            throw EngineFailure("MEDIA_ENGINE_ERROR", message)
        }

        update(jobId, 92, "Verifying output")
        val outFile = File(outputPath)
        if (!outFile.isFile || outFile.length() <= 0L) {
            throw EngineFailure("VALIDATION_FAILED", "FFmpegKit finished without producing an output file.")
        }
        val validation = NativeCore.validateOutput(outputPath, outputFormat, outputName)
        if (!validation.success) {
            val err = validation.error
            throw EngineFailure(err?.code ?: "VALIDATION_FAILED", err?.message ?: "The converted file failed signature validation.", warnings)
        }
        return EngineResult(outFile.length(), validation.validation, warnings.distinct(), "media")
    }

    // ---------------------------------------------------------------------------------------------
    // HEIC via Android ImageDecoder, followed by a Rust re-plan from PNG
    // ---------------------------------------------------------------------------------------------

    private suspend fun runHeic(
        jobId: String,
        root: JSONObject,
        settings: ConvertSettings,
        inputPath: String,
        outputPath: String,
        outputName: String,
        displayName: String,
        outputFormat: String,
        warnings: MutableList<String>,
    ): EngineResult {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            throw EngineFailure(
                "HEIC_UNSUPPORTED",
                "HEIC/HEIF decoding requires Android 9 (API 28) or newer. This device runs Android ${Build.VERSION.RELEASE}.",
            )
        }
        update(jobId, 10, "Decoding HEIC")
        val workDir = File(workRoot, "work/$jobId")
        val decoded = File(workDir, "heic/decoded.png")
        decoded.parentFile?.mkdirs()
        decodeHeicToPng(File(inputPath), decoded)
        checkCancelled(jobId)

        val plan2 = NativeCore.plan(buildPlanRequestJson("png", outputFormat, false, settings.lossless ?: false, 1, null))
            ?: throw EngineFailure("PLAN_FAILED", "Could not plan conversion of the decoded HEIC image.")
        if (!plan2.supported) {
            throw EngineFailure("UNSUPPORTED_CONVERSION", plan2.reason.ifBlank { "The decoded HEIC image cannot be converted to this target." })
        }
        val request2 = buildConvertRequestJson(
            jobId = jobId,
            inputPath = decoded.absolutePath,
            outputPath = outputPath,
            inputFormat = "png",
            outputFormat = outputFormat,
            displayName = displayName,
            animated = false,
            pages = 1,
            operation = null,
            settings = settings,
        )
        return when (plan2.engine) {
            "rust" -> {
                update(jobId, 35, "Converting image")
                val outcome = runNativeConvert(jobId, request2)
                if (!outcome.success) {
                    val err = outcome.error
                    throw EngineFailure(err?.code ?: "CONVERT_FAILED", err?.message ?: "Conversion failed.", outcome.warnings)
                }
                val out = File(outputPath)
                if (!out.isFile || out.length() <= 0L) {
                    throw EngineFailure("VALIDATION_FAILED", "The engine reported success but produced no output file.")
                }
                EngineResult(out.length(), outcome.validation, (warnings + outcome.warnings).distinct(), "platform+rust")
            }
            "media" -> {
                val result = runMedia(jobId, request2, decoded.absolutePath, outputFormat, outputName, warnings)
                result.copy(engine = "platform+media")
            }
            else -> throw EngineFailure("WRONG_ENGINE", "Decoded HEIC image requires an unsupported engine.")
        }
    }

    private fun decodeHeicToPng(input: File, output: File) {
        val bitmap: Bitmap = try {
            val source = android.graphics.ImageDecoder.createSource(input)
            android.graphics.ImageDecoder.decodeBitmap(source) { decoder, _, _ ->
                decoder.allocator = android.graphics.ImageDecoder.ALLOCATOR_SOFTWARE
            }
        } catch (oom: OutOfMemoryError) {
            throw EngineFailure("OUT_OF_MEMORY", "The HEIC image is too large to decode in memory on this device.")
        } catch (t: Throwable) {
            throw EngineFailure("HEIC_DECODE_FAILED", "Android's platform decoder could not decode this HEIC/HEIF image: ${t.message ?: t.javaClass.simpleName}")
        }
        try {
            val ok = FileOutputStream(output).use { out ->
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            }
            if (!ok) throw EngineFailure("HEIC_DECODE_FAILED", "Could not store the decoded HEIC image.")
        } catch (io: IOException) {
            throw EngineFailure("IO_ERROR", "Could not store the decoded HEIC image: ${io.message ?: "write error"}")
        } finally {
            bitmap.recycle()
        }
    }
}
