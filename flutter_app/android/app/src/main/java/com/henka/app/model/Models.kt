package com.henka.app.model

import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/** Static format metadata mirrored from the Rust format registry for UI labels and SAF MIME types. */
object Formats {
    data class CategoryInfo(
        val key: String,
        val title: String,
        val tagline: String,
        val blurb: String,
        val pickerMimes: Array<String>,
    )

    val categories: List<CategoryInfo> = listOf(
        CategoryInfo(
            key = "image",
            title = "Images",
            tagline = "Photos & graphics",
            blurb = "JPG, PNG, WebP, BMP, GIF, TIFF, ICO and HEIC (Android 9+).",
            pickerMimes = arrayOf("image/*"),
        ),
        CategoryInfo(
            key = "document",
            title = "Documents",
            tagline = "Docs & sheets",
            blurb = "Markdown and text to HTML or PDF, spreadsheets to CSV and back.",
            pickerMimes = arrayOf(
                "text/*",
                "application/pdf",
                "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                "application/vnd.ms-excel",
                "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
                "application/vnd.openxmlformats-officedocument.presentationml.presentation",
            ),
        ),
        CategoryInfo(
            key = "audio",
            title = "Audio",
            tagline = "Music & voice",
            blurb = "MP3, WAV, FLAC, AAC, M4A, OGG, OPUS, WMA, AIFF and ALAC inputs.",
            pickerMimes = arrayOf("audio/*"),
        ),
        CategoryInfo(
            key = "video",
            title = "Video",
            tagline = "Clips & soundtracks",
            blurb = "MP4, WebM or MKV, or extract the soundtrack as audio.",
            pickerMimes = arrayOf("video/*"),
        ),
        CategoryInfo(
            key = "archive",
            title = "Archives",
            tagline = "Zips & bundles",
            blurb = "Repackage between ZIP, TAR and TAR.GZ, or extract safely.",
            pickerMimes = arrayOf(
                "application/zip",
                "application/x-zip-compressed",
                "application/x-7z-compressed",
                "application/x-tar",
                "application/gzip",
                "application/x-gzip",
            ),
        ),
    )

    private val labels = mapOf(
        "jpg" to "JPG", "png" to "PNG", "webp" to "WebP", "bmp" to "BMP", "gif" to "GIF",
        "tiff" to "TIFF", "ico" to "ICO", "heic" to "HEIC / HEIF", "avif" to "AVIF",
        "pdf" to "PDF", "docx" to "DOCX", "doc" to "DOC", "txt" to "TXT", "rtf" to "RTF",
        "odt" to "ODT", "html" to "HTML", "epub" to "EPUB", "md" to "Markdown",
        "xlsx" to "XLSX", "xls" to "XLS", "csv" to "CSV", "pptx" to "PPTX", "ppt" to "PPT",
        "mp3" to "MP3", "wav" to "WAV", "flac" to "FLAC", "aac" to "AAC", "m4a" to "M4A",
        "ogg" to "OGG", "opus" to "OPUS", "wma" to "WMA", "aiff" to "AIFF", "alac" to "ALAC",
        "mp4" to "MP4", "mkv" to "MKV", "mov" to "MOV", "avi" to "AVI", "webm" to "WebM",
        "wmv" to "WMV", "flv" to "FLV", "3gp" to "3GP",
        "zip" to "ZIP", "7z" to "7Z", "tar" to "TAR", "gz" to "GZ", "tgz" to "TGZ",
        "extract" to "Extract files", "unknown" to "Unknown",
    )

    val unsupportedInputs: List<String> = listOf("avif", "docx", "doc", "rtf", "odt", "epub", "pptx", "ppt", "pdf")

    fun label(id: String): String = labels[id] ?: id.uppercase()

    fun mime(id: String): String = when (id) {
        "jpg" -> "image/jpeg"
        "png" -> "image/png"
        "webp" -> "image/webp"
        "bmp" -> "image/bmp"
        "gif" -> "image/gif"
        "tiff" -> "image/tiff"
        "ico" -> "image/x-icon"
        "heic" -> "image/heic"
        "avif" -> "image/avif"
        "pdf" -> "application/pdf"
        "txt" -> "text/plain"
        "html" -> "text/html"
        "md" -> "text/markdown"
        "xlsx" -> "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        "xls" -> "application/vnd.ms-excel"
        "csv" -> "text/csv"
        "mp3" -> "audio/mpeg"
        "wav" -> "audio/wav"
        "flac" -> "audio/flac"
        "aac" -> "audio/aac"
        "m4a", "alac" -> "audio/mp4"
        "ogg" -> "audio/ogg"
        "opus" -> "audio/opus"
        "wma" -> "audio/x-ms-wma"
        "aiff" -> "audio/aiff"
        "mp4" -> "video/mp4"
        "mkv" -> "video/x-matroska"
        "mov" -> "video/quicktime"
        "avi" -> "video/x-msvideo"
        "webm" -> "video/webm"
        "wmv" -> "video/x-ms-wmv"
        "flv" -> "video/x-flv"
        "3gp" -> "video/3gpp"
        "zip" -> "application/zip"
        "7z" -> "application/x-7z-compressed"
        "tar" -> "application/x-tar"
        "gz", "tgz" -> "application/gzip"
        else -> "application/octet-stream"
    }

    fun categoryLabel(key: String): String = categories.firstOrNull { it.key == key }?.title ?: "Files"

    fun category(key: String): String = when (key) {
        "jpg", "png", "webp", "bmp", "gif", "tiff", "ico", "heic", "avif" -> "image"
        "pdf", "docx", "doc", "txt", "rtf", "odt", "html", "epub", "md", "xlsx", "xls", "csv", "pptx", "ppt" -> "document"
        "mp3", "wav", "flac", "aac", "m4a", "ogg", "opus", "wma", "aiff", "alac" -> "audio"
        "mp4", "mkv", "mov", "avi", "webm", "wmv", "flv", "3gp" -> "video"
        "zip", "7z", "tar", "gz", "tgz" -> "archive"
        else -> "unsupported"
    }

    /** Remove all known extensions, including compound .tar.gz, to derive an output base name. */
    fun baseName(name: String): String {
        val clean = name.substringAfterLast('/').substringAfterLast('\\')
        val lower = clean.lowercase()
        val cut = when {
            lower.endsWith(".tar.gz") -> clean.length - 7
            lower.endsWith(".tar.bz2") -> clean.length - 8
            else -> {
                val dot = clean.lastIndexOf('.')
                if (dot > 0) dot else clean.length
            }
        }
        val base = clean.substring(0, cut).trim().trimEnd('.')
        return base.ifEmpty { "file" }
    }

    /** Keep local staging names free of spaces and path separators. Never used as a user-facing name. */
    fun sanitizeFileName(name: String, fallback: String = "file"): String {
        val leaf = name.substringAfterLast('/').substringAfterLast('\\')
        val cleaned = buildString {
            for (ch in leaf) {
                when {
                    ch.isLetterOrDigit() || ch == '.' || ch == '_' || ch == '-' -> append(ch)
                    else -> append('_')
                }
            }
        }.trim('.', ' ', '_')
        val limited = if (cleaned.length > 120) cleaned.takeLast(120) else cleaned
        return limited.ifEmpty { fallback }
    }

    fun suggestedOutputName(inputName: String, outputFormat: String, outputExtension: String): String {
        if (outputFormat == "extract") return "extracted_${Formats.sanitizeFileName(baseName(inputName))}"
        val base = baseName(inputName)
        val ext = outputExtension.ifEmpty { outputFormat }
        return "$base.$ext"
    }

    fun formatBytes(bytes: Long): String {
        if (bytes < 1024) return "$bytes B"
        val units = arrayOf("KB", "MB", "GB", "TB")
        var value = bytes.toDouble() / 1024.0
        var index = 0
        while (value >= 1024.0 && index < units.lastIndex) {
            value /= 1024.0
            index++
        }
        return if (value >= 100) String.format("%.0f %s", value, units[index])
        else String.format("%.1f %s", value, units[index])
    }
}

data class CoreError(val code: String, val message: String) {
    companion object {
        fun fromJson(obj: JSONObject?): CoreError? {
            if (obj == null || obj == JSONObject.NULL) return null
            return CoreError(obj.optString("code", "ERROR"), obj.optString("message", "Unknown error"))
        }
    }

    fun display(): String = message.ifBlank { code }
}

data class DetectedFile(
    val format: String,
    val label: String,
    val category: String,
    val mime: String,
    val confidence: String,
    val sizeBytes: Long,
    val supported: Boolean,
    val animated: Boolean,
    val pages: Int,
    val warnings: List<String>,
    val limitations: List<String>,
) {
    companion object {
        fun fromJson(obj: JSONObject): DetectedFile = DetectedFile(
            format = obj.optString("format", "unknown"),
            label = obj.optString("label", "Unknown"),
            category = obj.optString("category", "unsupported"),
            mime = obj.optString("mime", "application/octet-stream"),
            confidence = obj.optString("confidence", "low"),
            sizeBytes = obj.optLong("sizeBytes", 0L),
            supported = obj.optBoolean("supported", false),
            animated = obj.optBoolean("animated", false),
            pages = obj.optInt("pages", 1),
            warnings = obj.optJSONArray("warnings").toStringList(),
            limitations = obj.optJSONArray("limitations").toStringList(),
        )
    }
}

data class PlanTarget(
    val outputFormat: String,
    val outputLabel: String,
    val outputExtension: String,
    val engine: String,
    val reason: String,
    val limitations: List<String>,
) {
    companion object {
        fun fromJson(obj: JSONObject): PlanTarget = PlanTarget(
            outputFormat = obj.optString("outputFormat"),
            outputLabel = obj.optString("outputLabel"),
            outputExtension = obj.optString("outputExtension"),
            engine = obj.optString("engine", "none"),
            reason = obj.optString("reason"),
            limitations = obj.optJSONArray("limitations").toStringList(),
        )
    }
}

data class PlanResult(
    val supported: Boolean,
    val outputFormat: String,
    val outputLabel: String,
    val outputExtension: String,
    val category: String,
    val engine: String,
    val reason: String,
    val limitations: List<String>,
) {
    companion object {
        fun fromJson(obj: JSONObject): PlanResult = PlanResult(
            supported = obj.optBoolean("supported", false),
            outputFormat = obj.optString("outputFormat"),
            outputLabel = obj.optString("outputLabel"),
            outputExtension = obj.optString("outputExtension"),
            category = obj.optString("category", "unsupported"),
            engine = obj.optString("engine", "none"),
            reason = obj.optString("reason"),
            limitations = obj.optJSONArray("limitations").toStringList(),
        )
    }
}

data class ConvertOutcome(
    val success: Boolean,
    val error: CoreError?,
    val outputPath: String,
    val outputFormat: String,
    val outputBytes: Long,
    val warnings: List<String>,
    val validation: String,
) {
    companion object {
        fun fromJson(obj: JSONObject): ConvertOutcome = ConvertOutcome(
            success = obj.optBoolean("success", false),
            error = CoreError.fromJson(obj.optJSONObject("error")),
            outputPath = obj.optString("outputPath"),
            outputFormat = obj.optString("outputFormat"),
            outputBytes = obj.optLong("outputBytes", 0L),
            warnings = obj.optJSONArray("warnings").toStringList(),
            validation = obj.optString("validation"),
        )
    }
}

data class MediaArguments(
    val success: Boolean,
    val args: List<String>,
    val warnings: List<String>,
    val error: CoreError?,
)

data class ArchiveEntry(
    val path: String,
    val sizeBytes: Long,
    val compressedBytes: Long?,
    val isDir: Boolean,
    val encrypted: Boolean,
    val unsafePath: Boolean,
) {
    companion object {
        fun fromJson(obj: JSONObject): ArchiveEntry = ArchiveEntry(
            path = obj.optString("path"),
            sizeBytes = obj.optLong("sizeBytes", 0L),
            compressedBytes = if (obj.has("compressedBytes") && !obj.isNull("compressedBytes")) obj.optLong("compressedBytes") else null,
            isDir = obj.optBoolean("isDir", false),
            encrypted = obj.optBoolean("encrypted", false),
            unsafePath = obj.optBoolean("unsafePath", false),
        )
    }
}

data class ArchiveListing(
    val format: String,
    val entryCount: Int,
    val totalUncompressedBytes: Long,
    val entries: List<ArchiveEntry>,
    val truncated: Boolean,
    val warnings: List<String>,
) {
    companion object {
        fun fromJson(obj: JSONObject): ArchiveListing {
            val array = obj.optJSONArray("entries")
            val entries = ArrayList<ArchiveEntry>()
            if (array != null) {
                for (i in 0 until array.length()) {
                    val item = array.optJSONObject(i)
                    if (item != null) entries.add(ArchiveEntry.fromJson(item))
                }
            }
            return ArchiveListing(
                format = obj.optString("format"),
                entryCount = obj.optInt("entryCount", 0),
                totalUncompressedBytes = obj.optLong("totalUncompressedBytes", 0L),
                entries = entries,
                truncated = obj.optBoolean("truncated", false),
                warnings = obj.optJSONArray("warnings").toStringList(),
            )
        }
    }
}

/** Conversion options mirroring the Rust `Settings` struct. The password is never persisted. */
data class ConvertSettings(
    val quality: Int? = null,
    val lossless: Boolean? = null,
    val maxWidth: Int? = null,
    val maxHeight: Int? = null,
    val background: String? = null,
    val keepMetadata: Boolean? = null,
    val bitrateKbps: Int? = null,
    val sampleRate: Int? = null,
    val channels: Int? = null,
    val videoCodec: String? = null,
    val audioCodec: String? = null,
    val width: Int? = null,
    val height: Int? = null,
    val fps: Int? = null,
    val compressionLevel: Int? = null,
    val password: String? = null,
    val pageSize: String? = null,
    val orientation: String? = null,
) {
    fun toJson(includePassword: Boolean = true): JSONObject {
        val o = JSONObject()
        quality?.let { o.put("quality", it.coerceIn(1, 100)) }
        lossless?.let { o.put("lossless", it) }
        maxWidth?.let { if (it > 0) o.put("maxWidth", it) }
        maxHeight?.let { if (it > 0) o.put("maxHeight", it) }
        background?.let { o.put("background", it) }
        keepMetadata?.let { o.put("keepMetadata", it) }
        bitrateKbps?.let { if (it > 0) o.put("bitrateKbps", it) }
        sampleRate?.let { if (it > 0) o.put("sampleRate", it) }
        channels?.let { if (it > 0) o.put("channels", it) }
        videoCodec?.let { o.put("videoCodec", it) }
        audioCodec?.let { o.put("audioCodec", it) }
        width?.let { if (it > 0) o.put("width", it) }
        height?.let { if (it > 0) o.put("height", it) }
        fps?.let { if (it > 0) o.put("fps", it) }
        compressionLevel?.let { o.put("compressionLevel", it.coerceIn(0, 9)) }
        if (includePassword) password?.let { if (it.isNotEmpty()) o.put("password", it) }
        pageSize?.let { o.put("pageSize", it) }
        orientation?.let { o.put("orientation", it) }
        return o
    }

    companion object {
        fun fromJson(obj: JSONObject?): ConvertSettings {
            if (obj == null) return ConvertSettings()
            fun intOrNull(key: String): Int? = if (obj.has(key) && !obj.isNull(key)) obj.optInt(key) else null
            fun boolOrNull(key: String): Boolean? = if (obj.has(key) && !obj.isNull(key)) obj.optBoolean(key) else null
            fun strOrNull(key: String): String? = if (obj.has(key) && !obj.isNull(key)) obj.optString(key).ifEmpty { null } else null
            return ConvertSettings(
                quality = intOrNull("quality"),
                lossless = boolOrNull("lossless"),
                maxWidth = intOrNull("maxWidth"),
                maxHeight = intOrNull("maxHeight"),
                background = strOrNull("background"),
                keepMetadata = boolOrNull("keepMetadata"),
                bitrateKbps = intOrNull("bitrateKbps"),
                sampleRate = intOrNull("sampleRate"),
                channels = intOrNull("channels"),
                videoCodec = strOrNull("videoCodec"),
                audioCodec = strOrNull("audioCodec"),
                width = intOrNull("width"),
                height = intOrNull("height"),
                fps = intOrNull("fps"),
                compressionLevel = intOrNull("compressionLevel"),
                pageSize = strOrNull("pageSize"),
                orientation = strOrNull("orientation"),
            )
        }
    }
}

object JobStatus {
    const val QUEUED = "QUEUED"
    const val RUNNING = "RUNNING"
    const val DONE = "DONE"
    const val FAILED = "FAILED"
    const val CANCELLED = "CANCELLED"

    fun isFinished(status: String): Boolean = status == DONE || status == FAILED || status == CANCELLED
}

data class ConvertJob(
    val id: String = UUID.randomUUID().toString(),
    val inputUri: String,
    val inputName: String,
    val inputFormat: String,
    val inputLabel: String,
    val category: String,
    val outputFormat: String,
    val outputLabel: String,
    val outputExtension: String,
    val outputName: String,
    val outputUri: String?,
    val operation: String?,
    val animated: Boolean,
    val pages: Int,
    val settings: ConvertSettings,
    val status: String = JobStatus.QUEUED,
    val progress: Int = 0,
    val stage: String = "Queued",
    val warnings: List<String> = emptyList(),
    val errorCode: String? = null,
    val errorMessage: String? = null,
    val validation: String? = null,
    val outputBytes: Long = 0L,
    val createdAt: Long = System.currentTimeMillis(),
    val finishedAt: Long? = null,
) {
    fun toJson(): JSONObject {
        val o = JSONObject()
        o.put("id", id)
        o.put("inputUri", inputUri)
        o.put("inputName", inputName)
        o.put("inputFormat", inputFormat)
        o.put("inputLabel", inputLabel)
        o.put("category", category)
        o.put("outputFormat", outputFormat)
        o.put("outputLabel", outputLabel)
        o.put("outputExtension", outputExtension)
        o.put("outputName", outputName)
        if (outputUri != null) o.put("outputUri", outputUri)
        if (operation != null) o.put("operation", operation)
        o.put("animated", animated)
        o.put("pages", pages)
        // Password is deliberately excluded from persistence.
        o.put("settings", settings.toJson(includePassword = false))
        o.put("status", status)
        o.put("progress", progress)
        o.put("stage", stage)
        o.put("warnings", JSONArray(warnings))
        if (errorCode != null) o.put("errorCode", errorCode)
        if (errorMessage != null) o.put("errorMessage", errorMessage)
        if (validation != null) o.put("validation", validation)
        o.put("outputBytes", outputBytes)
        o.put("createdAt", createdAt)
        if (finishedAt != null) o.put("finishedAt", finishedAt)
        return o
    }

    companion object {
        fun fromJson(o: JSONObject): ConvertJob = ConvertJob(
            id = o.optString("id", UUID.randomUUID().toString()),
            inputUri = o.optString("inputUri"),
            inputName = o.optString("inputName"),
            inputFormat = o.optString("inputFormat"),
            inputLabel = o.optString("inputLabel"),
            category = o.optString("category"),
            outputFormat = o.optString("outputFormat"),
            outputLabel = o.optString("outputLabel"),
            outputExtension = o.optString("outputExtension"),
            outputName = o.optString("outputName"),
            outputUri = o.optString("outputUri").ifEmpty { null },
            operation = o.optString("operation").ifEmpty { null },
            animated = o.optBoolean("animated", false),
            pages = o.optInt("pages", 1),
            settings = ConvertSettings.fromJson(o.optJSONObject("settings")),
            status = o.optString("status", JobStatus.QUEUED),
            progress = o.optInt("progress", 0),
            stage = o.optString("stage", "Queued"),
            warnings = o.optJSONArray("warnings").toStringList(),
            errorCode = o.optString("errorCode").ifEmpty { null },
            errorMessage = o.optString("errorMessage").ifEmpty { null },
            validation = o.optString("validation").ifEmpty { null },
            outputBytes = o.optLong("outputBytes", 0L),
            createdAt = o.optLong("createdAt", System.currentTimeMillis()),
            finishedAt = if (o.has("finishedAt") && !o.isNull("finishedAt")) o.optLong("finishedAt") else null,
        )
    }
}

data class HistoryRecord(
    val id: String = UUID.randomUUID().toString(),
    val inputName: String,
    val inputFormat: String,
    val outputFormat: String,
    val outputLabel: String,
    val outputName: String,
    val outputUri: String?,
    val operation: String?,
    val status: String,
    val outputBytes: Long,
    val createdAt: Long,
    val finishedAt: Long,
    val validation: String?,
    val engine: String?,
    val warnings: List<String>,
    val errorCode: String?,
    val errorMessage: String?,
) {
    fun toJson(): JSONObject {
        val o = JSONObject()
        o.put("id", id)
        o.put("inputName", inputName)
        o.put("inputFormat", inputFormat)
        o.put("outputFormat", outputFormat)
        o.put("outputLabel", outputLabel)
        o.put("outputName", outputName)
        if (outputUri != null) o.put("outputUri", outputUri)
        if (operation != null) o.put("operation", operation)
        o.put("status", status)
        o.put("outputBytes", outputBytes)
        o.put("createdAt", createdAt)
        o.put("finishedAt", finishedAt)
        if (validation != null) o.put("validation", validation)
        if (engine != null) o.put("engine", engine)
        o.put("warnings", JSONArray(warnings))
        if (errorCode != null) o.put("errorCode", errorCode)
        if (errorMessage != null) o.put("errorMessage", errorMessage)
        return o
    }

    companion object {
        fun fromJson(o: JSONObject): HistoryRecord = HistoryRecord(
            id = o.optString("id", UUID.randomUUID().toString()),
            inputName = o.optString("inputName"),
            inputFormat = o.optString("inputFormat"),
            outputFormat = o.optString("outputFormat"),
            outputLabel = o.optString("outputLabel"),
            outputName = o.optString("outputName"),
            outputUri = o.optString("outputUri").ifEmpty { null },
            operation = o.optString("operation").ifEmpty { null },
            status = o.optString("status"),
            outputBytes = o.optLong("outputBytes", 0L),
            createdAt = o.optLong("createdAt"),
            finishedAt = o.optLong("finishedAt"),
            validation = o.optString("validation").ifEmpty { null },
            engine = o.optString("engine").ifEmpty { null },
            warnings = o.optJSONArray("warnings").toStringList(),
            errorCode = o.optString("errorCode").ifEmpty { null },
            errorMessage = o.optString("errorMessage").ifEmpty { null },
        )
    }
}

fun JSONArray?.toStringList(): List<String> {
    if (this == null) return emptyList()
    val out = ArrayList<String>(length())
    for (i in 0 until length()) {
        val value = optString(i, "")
        if (value.isNotEmpty()) out.add(value)
    }
    return out
}

fun parseJobs(raw: String?): List<ConvertJob> {
    if (raw.isNullOrBlank()) return emptyList()
    return try {
        val array = JSONArray(raw)
        val out = ArrayList<ConvertJob>(array.length())
        for (i in 0 until array.length()) {
            val item = array.optJSONObject(i) ?: continue
            out.add(ConvertJob.fromJson(item))
        }
        out
    } catch (_: Exception) {
        emptyList()
    }
}

fun jobsToJson(jobs: List<ConvertJob>): String = JSONArray().also { array ->
    jobs.forEach { array.put(it.toJson()) }
}.toString()

fun parseHistory(raw: String?): List<HistoryRecord> {
    if (raw.isNullOrBlank()) return emptyList()
    return try {
        val array = JSONArray(raw)
        val out = ArrayList<HistoryRecord>(array.length())
        for (i in 0 until array.length()) {
            val item = array.optJSONObject(i) ?: continue
            out.add(HistoryRecord.fromJson(item))
        }
        out
    } catch (_: Exception) {
        emptyList()
    }
}

fun historyToJson(records: List<HistoryRecord>): String = JSONArray().also { array ->
    records.forEach { array.put(it.toJson()) }
}.toString()

/** Serialize a conversion request in the camelCase shape expected by henka-core. */
fun buildConvertRequestJson(
    jobId: String,
    inputPath: String,
    outputPath: String,
    inputFormat: String,
    outputFormat: String,
    displayName: String,
    animated: Boolean,
    pages: Int,
    operation: String?,
    settings: ConvertSettings,
): String {
    val o = JSONObject()
    o.put("jobId", jobId)
    o.put("inputPath", inputPath)
    o.put("outputPath", outputPath)
    o.put("inputFormat", inputFormat)
    o.put("outputFormat", outputFormat)
    o.put("settings", settings.toJson(includePassword = true))
    o.put("displayName", displayName)
    if (operation != null) o.put("operation", operation)
    o.put("animated", animated)
    o.put("pages", pages.coerceAtLeast(1))
    return o.toString()
}

fun buildPlanRequestJson(
    inputFormat: String,
    outputFormat: String,
    animated: Boolean,
    lossless: Boolean,
    pages: Int,
    operation: String?,
): String {
    val o = JSONObject()
    o.put("inputFormat", inputFormat)
    o.put("outputFormat", outputFormat)
    o.put("animated", animated)
    o.put("lossless", lossless)
    o.put("pages", pages.coerceAtLeast(1))
    if (operation != null) o.put("operation", operation)
    return o.toString()
}
