package com.henka.app.nativebridge

import com.henka.app.model.ArchiveListing
import com.henka.app.model.ConvertOutcome
import com.henka.app.model.CoreError
import com.henka.app.model.DetectedFile
import com.henka.app.model.MediaArguments
import com.henka.app.model.PlanResult
import com.henka.app.model.PlanTarget
import com.henka.app.model.toStringList
import org.json.JSONObject

data class ProgressSnapshot(
    val jobId: String,
    val percent: Int,
    val stage: String,
    val active: Boolean,
    val cancelled: Boolean,
)

data class PreparedHtml(
    val success: Boolean,
    val htmlPath: String,
    val bytes: Long,
    val title: String,
    val warnings: List<String>,
    val error: CoreError?,
)

data class ValidationResult(
    val success: Boolean,
    val format: String,
    val label: String,
    val bytes: Long,
    val validation: String,
    val error: CoreError?,
)

class NativeCallException(message: String) : Exception(message)

/**
 * JNI facade over the Rust `henka-core` library. All format detection, planning, conversion,
 * archive handling and validation happens in Rust; Kotlin only marshals JSON across the boundary.
 */
object NativeCore {
    init {
        System.loadLibrary("henka_core")
    }

    @JvmStatic external fun nativeVersion(): String
    @JvmStatic external fun nativeDetectFile(path: String, displayName: String): String
    @JvmStatic external fun nativeAvailableTargets(inputFormat: String, animated: Boolean, lossless: Boolean, pages: Int): String
    @JvmStatic external fun nativePlan(requestJson: String): String
    @JvmStatic external fun nativeConvert(requestJson: String): String
    @JvmStatic external fun nativeCancel(jobId: String)
    @JvmStatic external fun nativeProgress(jobId: String): String
    @JvmStatic external fun nativeMediaArguments(requestJson: String): String
    @JvmStatic external fun nativePrepareHtml(inputPath: String, inputFormat: String, displayName: String, outputHtmlPath: String): String
    @JvmStatic external fun nativeValidateOutput(path: String, expectedFormat: String, displayName: String): String
    @JvmStatic external fun nativeListArchive(path: String, displayName: String, limit: Int): String

    fun version(): String = try {
        nativeVersion()
    } catch (t: Throwable) {
        "unavailable (${t.javaClass.simpleName})"
    }

    fun isAvailable(): Boolean = try {
        nativeVersion().isNotEmpty()
    } catch (_: Throwable) {
        false
    }

    fun detect(path: String, displayName: String?): DetectedFile? {
        val raw = nativeDetectFile(path, displayName ?: "")
        if (raw.isBlank()) return null
        return try {
            DetectedFile.fromJson(JSONObject(raw))
        } catch (_: Exception) {
            null
        }
    }

    fun availableTargets(inputFormat: String, animated: Boolean, lossless: Boolean, pages: Int): List<PlanTarget> {
        val raw = nativeAvailableTargets(inputFormat, animated, lossless, pages.coerceAtLeast(1))
        if (raw.isBlank()) return emptyList()
        return try {
            val array = org.json.JSONArray(raw)
            val out = ArrayList<PlanTarget>(array.length())
            for (i in 0 until array.length()) {
                val obj = array.optJSONObject(i) ?: continue
                out.add(PlanTarget.fromJson(obj))
            }
            out
        } catch (_: Exception) {
            emptyList()
        }
    }

    fun plan(requestJson: String): PlanResult? {
        val raw = nativePlan(requestJson)
        if (raw.isBlank()) return null
        return try {
            PlanResult.fromJson(JSONObject(raw))
        } catch (_: Exception) {
            null
        }
    }

    fun convert(requestJson: String): ConvertOutcome {
        val raw = nativeConvert(requestJson)
        if (raw.isBlank()) {
            return ConvertOutcome(
                success = false,
                error = CoreError("NATIVE_EMPTY_RESPONSE", "The native engine returned an empty response."),
                outputPath = "",
                outputFormat = "",
                outputBytes = 0,
                warnings = emptyList(),
                validation = "",
            )
        }
        return try {
            ConvertOutcome.fromJson(JSONObject(raw))
        } catch (t: Throwable) {
            ConvertOutcome(
                success = false,
                error = CoreError("NATIVE_BAD_RESPONSE", "Could not read the native engine response: ${t.message ?: t.javaClass.simpleName}"),
                outputPath = "",
                outputFormat = "",
                outputBytes = 0,
                warnings = emptyList(),
                validation = "",
            )
        }
    }

    fun cancel(jobId: String) {
        try {
            nativeCancel(jobId)
        } catch (_: Throwable) {
            // Cancellation is best-effort across the JNI boundary.
        }
    }

    fun progress(jobId: String): ProgressSnapshot {
        val fallback = ProgressSnapshot(jobId, 0, "Queued", false, false)
        return try {
            val raw = nativeProgress(jobId)
            if (raw.isBlank()) return fallback
            val o = JSONObject(raw)
            ProgressSnapshot(
                jobId = o.optString("jobId", jobId),
                percent = o.optInt("percent", 0),
                stage = o.optString("stage", ""),
                active = o.optBoolean("active", false),
                cancelled = o.optBoolean("cancelled", false),
            )
        } catch (_: Exception) {
            fallback
        }
    }

    fun mediaArguments(requestJson: String): MediaArguments {
        return try {
            val raw = nativeMediaArguments(requestJson)
            if (raw.isBlank()) {
                return MediaArguments(false, emptyList(), emptyList(), CoreError("NATIVE_EMPTY_RESPONSE", "The native argument planner returned an empty response."))
            }
            val o = JSONObject(raw)
            MediaArguments(
                success = o.optBoolean("success", false),
                args = o.optJSONArray("args").toStringList(),
                warnings = o.optJSONArray("warnings").toStringList(),
                error = CoreError.fromJson(o.optJSONObject("error")),
            )
        } catch (t: Throwable) {
            MediaArguments(false, emptyList(), emptyList(), CoreError("NATIVE_BAD_RESPONSE", "Could not read FFmpeg arguments: ${t.message ?: "parse error"}"))
        }
    }

    fun prepareHtml(inputPath: String, inputFormat: String, displayName: String, outputHtmlPath: String): PreparedHtml {
        return try {
            val raw = nativePrepareHtml(inputPath, inputFormat, displayName, outputHtmlPath)
            val o = JSONObject(raw)
            PreparedHtml(
                success = o.optBoolean("success", false),
                htmlPath = o.optString("htmlPath"),
                bytes = o.optLong("bytes", 0L),
                title = o.optString("title"),
                warnings = o.optJSONArray("warnings").toStringList(),
                error = CoreError.fromJson(o.optJSONObject("error")),
            )
        } catch (t: Throwable) {
            PreparedHtml(false, "", 0, "", emptyList(), CoreError("NATIVE_BAD_RESPONSE", "Could not prepare HTML: ${t.message ?: "parse error"}"))
        }
    }

    fun validateOutput(path: String, expectedFormat: String, displayName: String): ValidationResult {
        return try {
            val raw = nativeValidateOutput(path, expectedFormat, displayName)
            val o = JSONObject(raw)
            ValidationResult(
                success = o.optBoolean("success", false),
                format = o.optString("format"),
                label = o.optString("label"),
                bytes = o.optLong("bytes", 0L),
                validation = o.optString("validation"),
                error = CoreError.fromJson(o.optJSONObject("error")),
            )
        } catch (t: Throwable) {
            ValidationResult(false, "", "", 0, "", CoreError("VALIDATION_FAILED", "Could not validate output: ${t.message ?: "parse error"}"))
        }
    }

    fun listArchive(path: String, displayName: String, limit: Int = 500): Pair<ArchiveListing?, CoreError?> {
        return try {
            val raw = nativeListArchive(path, displayName, limit)
            val o = JSONObject(raw)
            if (o.optBoolean("success", false)) {
                val listing = o.optJSONObject("listing")?.let { ArchiveListing.fromJson(it) }
                Pair(listing, if (listing == null) CoreError("ARCHIVE_ERROR", "The archive listing was empty.") else null)
            } else {
                Pair(null, CoreError.fromJson(o.optJSONObject("error")) ?: CoreError("ARCHIVE_ERROR", "Could not list this archive."))
            }
        } catch (t: Throwable) {
            Pair(null, CoreError("ARCHIVE_ERROR", "Could not list this archive: ${t.message ?: "parse error"}"))
        }
    }
}
