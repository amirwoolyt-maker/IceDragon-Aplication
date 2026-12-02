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
 * HTTP(S) downloads and Telegram TDLib downloads, supports physical file rename
 * & deletion, and provides accurate extension/URL/MIME auto-categorization.
 */
object DownloadStorageHelper {
    private const val PREFS_NAME = "omnix_storage_prefs"
    private const val KEY_LOCATION_TYPE = "location_type"
    private const val KEY_CUSTOM_PATH = "custom_path"
    private const val BUFFER_SIZE = 128 * 1024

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

    private fun extractCleanExtension(candidate: String): String {
        val noFragment = candidate.substringBefore('#').substringBefore('?').trim()
        val unnumbered = noFragment.replace(Regex("""\s*\(\d+\)(?=\.[^./\\]+$)"""), "")
        return unnumbered.substringAfterLast('.', "").trim().lowercase()
    }

    fun guessMime(fileName: String): String {
        val ext = extractCleanExtension(fileName)
        return when (ext) {
            "apk" -> "application/vnd.android.package-archive"
            "xapk", "apkm", "apks", "aab" -> "application/octet-stream"
            "zip" -> "application/zip"
            "rar" -> "application/vnd.rar"
            "7z" -> "application/x-7z-compressed"
            "tar", "gz", "tgz" -> "application/gzip"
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

    fun autoCategory(
        fileName: String,
        mime: String = "",
        rawUrl: String = "",
    ): String {
        val candidates = mutableListOf(extractCleanExtension(fileName))
        if (rawUrl.isNotBlank()) {
            val parsed = runCatching { Uri.parse(rawUrl) }.getOrNull()
            if (parsed != null) {
                parsed.lastPathSegment?.let { candidates.add(extractCleanExtension(it)) }
                for (key in listOf("file", "filename", "name", "download")) {
                    parsed.getQueryParameter(key)?.let { candidates.add(extractCleanExtension(it)) }
                }
            }
            candidates.add(extractCleanExtension(rawUrl))
        }

        val m = mime.lowercase()
        if (m.contains("package-archive")) return "apk"

        for (ext in candidates) {
            if (ext.isBlank()) continue
            when {
                ext in setOf("apk", "apks", "apkm", "xapk", "aab") -> return "apk"
                ext in setOf("mp4", "mkv", "avi", "mov", "webm", "m4v", "ts", "flv", "3gp") -> return "video"
                ext in setOf("mp3", "m4a", "flac", "wav", "ogg", "opus", "aac") -> return "audio"
                ext in setOf("zip", "rar", "7z", "tar", "gz", "bz2", "xz", "iso", "tgz") -> return "archive"
                ext in setOf("pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "epub") -> return "document"
            }
        }
        return when {
            m.startsWith("video/") -> "video"
            m.startsWith("audio/") -> "audio"
            m.startsWith("text/") || m.contains("pdf") -> "document"
            m.contains("zip") || m.contains("rar") || m.contains("compressed") -> "archive"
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
     * Moves or copies [source] (or merges multiple chunk files in one single pass)
     * into the user's configured storage destination without double disk copies.
     */
    fun exportFile(
        context: Context,
        source: File,
        fileName: String,
        mime: String = guessMime(fileName),
    ): String = exportChunkFiles(context, listOf(source), fileName, mime)

    fun exportChunkFiles(
        context: Context,
        sources: List<File>,
        fileName: String,
        mime: String = guessMime(fileName),
    ): String {
        val locType = getLocationType(context)
        val customPath = getCustomPath(context)

        fun copyAllTo(out: java.io.OutputStream) {
            out.buffered(BUFFER_SIZE).use { bos ->
                val buf = ByteArray(BUFFER_SIZE)
                for (src in sources) {
                    if (!src.exists()) continue
                    src.inputStream().use { input ->
                        while (true) {
                            val r = input.read(buf)
                            if (r <= 0) break
                            bos.write(buf, 0, r)
                        }
                    }
                }
                bos.flush()
            }
        }

        if (locType == "custom" && customPath.isNotBlank()) {
            val directDir = File(customPath)
            val directResult = runCatching {
                if ((directDir.exists() || directDir.mkdirs()) && directDir.canWrite()) {
                    val dest = uniqueFile(directDir, fileName)
                    dest.outputStream().use { copyAllTo(it) }
                    Uri.fromFile(dest).toString()
                } else {
                    null
                }
            }.getOrNull()
            if (directResult != null) return directResult
        }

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
                    resolver.openOutputStream(uri)?.use { copyAllTo(it) }
                        ?: throw IllegalStateException("Cannot open MediaStore output stream")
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

        val fallbackSub = if (locType == "publicDownloads") "" else "Omnix"
        val base = context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: context.filesDir
        val dir = (if (fallbackSub.isNotBlank()) File(base, fallbackSub) else base).apply { mkdirs() }
        val dest = uniqueFile(dir, fileName)
        dest.outputStream().use { copyAllTo(it) }
        return Uri.fromFile(dest).toString()
    }

    /**
     * Renames a physical `file://` or `content://` exported file on device storage,
     * falling back to copy-and-delete when MediaStore blocks direct DISPLAY_NAME updates.
     */
    fun renameExportedFile(context: Context, localUri: String, newName: String): String {
        if (localUri.isBlank() || newName.isBlank()) return localUri
        val uri = runCatching { Uri.parse(localUri) }.getOrNull() ?: return localUri

        if (uri.scheme == "file" && uri.path != null) {
            val oldFile = File(uri.path!!)
            if (oldFile.exists() && oldFile.parentFile != null) {
                val dest = uniqueFile(oldFile.parentFile!!, newName)
                if (oldFile.renameTo(dest)) {
                    return Uri.fromFile(dest).toString()
                }
            }
            return localUri
        }

        if (uri.scheme == "content" && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val updated = runCatching {
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, newName)
                }
                context.contentResolver.update(uri, values, null, null) > 0
            }.getOrDefault(false)
            if (updated) return localUri

            // Fallback: copy content stream into a newly named file in storage and delete old entry.
            val tmp = File.createTempFile("omnix_rename_", ".tmp", context.cacheDir)
            try {
                val copied = runCatching {
                    context.contentResolver.openInputStream(uri)?.use { input ->
                        tmp.outputStream().buffered(BUFFER_SIZE).use { out ->
                            input.copyTo(out, BUFFER_SIZE)
                        }
                    } != null
                }.getOrDefault(false)
                if (copied && tmp.exists() && tmp.length() > 0L) {
                    val newUri = exportFile(context, tmp, newName, guessMime(newName))
                    if (newUri.isNotBlank() && newUri != localUri) {
                        runCatching { context.contentResolver.delete(uri, null, null) }
                        return newUri
                    }
                }
            } finally {
                tmp.delete()
            }
        }
        return localUri
    }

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
