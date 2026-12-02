package com.icedragon.apphub

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import java.io.File

/**
 * Shared storage & media helper for ChunkedDownloader and TelegramTdManager.
 * Applies the user's Download Storage Location preference consistently across
 * HTTP(S) downloads and Telegram TDLib downloads, and provides safe deletion
 * of exported files + MIME / auto-category inference.
 */
object DownloadStorageHelper {
    private const val PREFS_NAME = "omnix_storage_prefs"
    private const val KEY_LOCATION_TYPE = "location_type"
    private const val KEY_CUSTOM_PATH = "custom_path"
    private const val BUFFER_SIZE = 64 * 1024

    fun saveStoragePreference(context: Context, locationType: String, customPath: String) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).edit()
            .putString(KEY_LOCATION_TYPE, locationType.ifBlank { "recommended" })
            .putString(KEY_CUSTOM_PATH, customPath.trim())
            .apply()
    }

    fun getLocationType(context: Context): String =
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_LOCATION_TYPE, "recommended") ?: "recommended"

    fun getCustomPath(context: Context): String =
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_CUSTOM_PATH, "") ?: ""

    fun guessMime(fileName: String): String {
        val ext = fileName.substringAfterLast('.', "").lowercase()
        return when (ext) {
            "apk" -> "application/vnd.android.package-archive"
            "xapk", "apkm", "apks" -> "application/octet-stream"
            "zip" -> "application/zip"
            "rar" -> "application/vnd.rar"
            "7z" -> "application/x-7z-compressed"
            "tar", "gz" -> "application/gzip"
            "mp4", "m4v" -> "video/mp4"
            "mkv" -> "video/x-matroska"
            "webm" -> "video/webm"
            "mp3" -> "audio/mpeg"
            "m4a" -> "audio/mp4"
            "ogg" -> "audio/ogg"
            "flac" -> "audio/flac"
            "pdf" -> "application/pdf"
            else -> MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
                ?: "application/octet-stream"
        }
    }

    fun autoCategory(fileName: String, mime: String = ""): String {
        val ext = fileName.substringAfterLast('.', "").lowercase()
        val m = mime.lowercase()
        return when {
            ext in setOf("apk", "apks", "apkm", "xapk") || m.contains("package-archive") -> "apk"
            ext in setOf("mp4", "mkv", "avi", "mov", "webm", "m4v", "ts", "flv", "3gp") ||
                m.startsWith("video/") -> "video"
            ext in setOf("mp3", "m4a", "flac", "wav", "ogg", "opus", "aac") ||
                m.startsWith("audio/") -> "audio"
            ext in setOf("zip", "rar", "7z", "tar", "gz", "bz2", "xz", "iso") -> "archive"
            ext in setOf("pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "epub") ||
                m.startsWith("text/") || m.contains("pdf") -> "document"
            else -> "other"
        }
    }

    fun uniqueFile(dir: File, name: String): File {
        var candidate = File(dir, name)
        if (!candidate.exists()) return candidate
        val dot = name.lastIndexOf('.')
        val stem = if (dot > 0) name.substring(0, dot) else name
        val ext = if (dot > 0) name.substring(dot) else ""
        var i = 1
        while (candidate.exists() && i < 10_000) {
            candidate = File(dir, "$stem ($i)$ext")
            i++
        }
        return candidate
    }

    /**
     * Moves or copies [source] into the user's configured storage destination
     * and returns an openable/deletable URI string (`content://...` or `file://...`).
     */
    fun exportFile(
        context: Context,
        source: File,
        fileName: String,
        mime: String = guessMime(fileName),
    ): String {
        val locType = getLocationType(context)
        val customPath = getCustomPath(context)

        // 1) Custom filesystem directory if explicitly configured & writable.
        if (locType == "custom" && customPath.isNotBlank()) {
            val directDir = File(customPath)
            val directResult = runCatching {
                if ((directDir.exists() || directDir.mkdirs()) && directDir.canWrite()) {
                    val dest = uniqueFile(directDir, fileName)
                    source.inputStream().use { input ->
                        dest.outputStream().use { out -> input.copyTo(out, BUFFER_SIZE) }
                    }
                    Uri.fromFile(dest).toString()
                } else {
                    null
                }
            }.getOrNull()
            if (directResult != null) return directResult
        }

        // 2) MediaStore Downloads on Android 10+ (respecting recommended, publicDownloads, or Download subfolder).
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val relPath = when (locType) {
                "publicDownloads" -> Environment.DIRECTORY_DOWNLOADS
                "custom" -> {
                    val lower = customPath.replace('\\', '/')
                    val marker = listOf("/Download/", "/Downloads/")
                        .firstNotNullOfOrNull { key ->
                            val idx = lower.indexOf(key, ignoreCase = true)
                            if (idx >= 0) lower.substring(idx + key.length).trim('/') else null
                        }
                    if (!marker.isNullOrBlank()) {
                        "${Environment.DIRECTORY_DOWNLOADS}/$marker"
                    } else {
                        val leaf = File(customPath).name.takeIf { it.isNotBlank() } ?: "Omnix"
                        "${Environment.DIRECTORY_DOWNLOADS}/Omnix/$leaf"
                    }
                }
                else -> "${Environment.DIRECTORY_DOWNLOADS}/Omnix"
            }

            val exported = runCatching {
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                    put(MediaStore.Downloads.MIME_TYPE, mime)
                    put(MediaStore.Downloads.RELATIVE_PATH, relPath)
                    put(MediaStore.Downloads.IS_PENDING, 1)
                }
                val resolver = context.contentResolver
                val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                    ?: return@runCatching null
                try {
                    resolver.openOutputStream(uri)?.use { out ->
                        source.inputStream().use { input -> input.copyTo(out, BUFFER_SIZE) }
                    } ?: throw IllegalStateException("Cannot open MediaStore output stream")
                    values.clear()
                    values.put(MediaStore.Downloads.IS_PENDING, 0)
                    resolver.update(uri, values, null, null)
                    uri.toString()
                } catch (t: Throwable) {
                    runCatching { resolver.delete(uri, null, null) }
                    throw t
                }
            }.getOrNull()
            if (exported != null) return exported
        }

        // 3) Fallback to app external files Downloads dir (no permission needed).
        val fallbackSub = if (locType == "publicDownloads") "" else "Omnix"
        val base = context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: context.filesDir
        val dir = (if (fallbackSub.isNotBlank()) File(base, fallbackSub) else base).apply { mkdirs() }
        val dest = uniqueFile(dir, fileName)
        source.inputStream().use { input ->
            dest.outputStream().use { out -> input.copyTo(out, BUFFER_SIZE) }
        }
        return Uri.fromFile(dest).toString()
    }

    /**
     * Deletes an already-exported file from MediaStore or local storage.
     */
    fun deleteStoredFile(context: Context, localUri: String): Boolean {
        if (localUri.isBlank()) return false
        return runCatching {
            val uri = Uri.parse(localUri)
            when (uri.scheme) {
                "content" -> context.contentResolver.delete(uri, null, null) > 0
                "file" -> uri.path?.let { File(it).delete() } ?: false
                else -> File(localUri).delete()
            }
        }.getOrDefault(false)
    }
}
