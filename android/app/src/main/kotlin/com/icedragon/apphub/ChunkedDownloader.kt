package com.icedragon.apphub

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import android.webkit.URLUtil
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * Multi-connection HTTP/HTTPS downloader (IDM/ABDM style) supporting redirects,
 * Content-Disposition filenames, 4-thread Range chunking, and pause/resume.
 */
class ChunkedDownloader(private val context: Context) {

    data class TaskState(
        val id: Long,
        val url: String,
        var title: String,
        var status: String, // pending, running, paused, completed, failed
        var reason: Int = 0,
        var reasonText: String = "",
        var totalBytes: Long = -1L,
        val downloadedBytes: AtomicLong = AtomicLong(0L),
        var localUri: String = "",
        var tempFilePath: String = "",
        var supportsRanges: Boolean = false,
        val cancelled: AtomicBoolean = AtomicBoolean(false),
        val paused: AtomicBoolean = AtomicBoolean(false),
    ) {
        fun toMap(): Map<String, Any?> = mapOf(
            "id" to id,
            "url" to url,
            "title" to title,
            "status" to status,
            "reason" to reason,
            "reasonText" to reasonText,
            "totalBytes" to totalBytes,
            "downloadedBytes" to downloadedBytes.get(),
            "localUri" to localUri,
        )

        fun toJson(): JSONObject = JSONObject().apply {
            put("id", id)
            put("url", url)
            put("title", title)
            put("status", status)
            put("reason", reason)
            put("reasonText", reasonText)
            put("totalBytes", totalBytes)
            put("downloadedBytes", downloadedBytes.get())
            put("localUri", localUri)
            put("tempFilePath", tempFilePath)
            put("supportsRanges", supportsRanges)
        }
    }

    private val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val tasks = ConcurrentHashMap<Long, TaskState>()
    private val taskExecutor = Executors.newFixedThreadPool(3)
    private val nextId = AtomicLong(System.currentTimeMillis())

    init {
        loadPersistedTasks()
    }

    fun enqueue(rawUrl: String, rawTitle: String): Long? {
        val uri = normalizeUri(rawUrl) ?: return null
        if (uri.scheme !in setOf("http", "https") || uri.host.isNullOrBlank() || !uri.userInfo.isNullOrBlank()) {
            return null
        }
        val id = nextId.incrementAndGet()
        val initialTitle = sanitizeFileName(rawTitle.ifBlank { guessNameFromUri(uri) })
        val tempFile = File(workDir(), "task_$id.part")
        val state = TaskState(
            id = id,
            url = uri.toString(),
            title = initialTitle,
            status = "pending",
            tempFilePath = tempFile.absolutePath,
        )
        tasks[id] = state
        persistTasks()
        taskExecutor.submit { runDownload(state) }
        return id
    }

    fun list(): List<Map<String, Any?>> =
        tasks.values.sortedByDescending { it.id }.map { it.toMap() }

    fun pause(id: Long): Boolean {
        val task = tasks[id] ?: return false
        if (task.status != "running" && task.status != "pending") return false
        task.paused.set(true)
        task.status = "paused"
        task.reasonText = "Paused"
        persistTasks()
        return true
    }

    fun resume(id: Long): Boolean {
        val task = tasks[id] ?: return false
        if (task.status != "paused" && task.status != "failed") return false
        task.paused.set(false)
        task.cancelled.set(false)
        task.status = "pending"
        task.reasonText = ""
        persistTasks()
        taskExecutor.submit { runDownload(task) }
        return true
    }

    fun cancel(id: Long): Boolean {
        val task = tasks.remove(id) ?: return false
        task.cancelled.set(true)
        runCatching { File(task.tempFilePath).delete() }
        persistTasks()
        return true
    }

    fun forget(id: Long): Boolean {
        val removed = tasks.remove(id) != null
        persistTasks()
        return removed
    }

    private fun runDownload(task: TaskState) {
        if (task.cancelled.get() || task.paused.get()) return
        task.status = "running"
        task.reasonText = ""
        persistTasks()

        try {
            val probe = probeUrl(task.url)
            if (task.cancelled.get() || task.paused.get()) return

            if (probe.suggestedName.isNotBlank() && isGenericName(task.title)) {
                task.title = sanitizeFileName(probe.suggestedName)
            }
            task.totalBytes = probe.contentLength
            task.supportsRanges = probe.acceptRanges && probe.contentLength >= CHUNK_THRESHOLD

            val tempFile = File(task.tempFilePath).apply { parentFile?.mkdirs() }
            if (task.supportsRanges && probe.contentLength > 0L) {
                downloadChunked(task, probe.finalUrl, probe.contentLength, tempFile)
            } else {
                downloadSingle(task, probe.finalUrl, tempFile)
            }

            if (task.cancelled.get()) {
                runCatching { tempFile.delete() }
                return
            }
            if (task.paused.get()) {
                task.status = "paused"
                task.reasonText = "Paused"
                persistTasks()
                return
            }

            val finalUri = exportToDownloads(tempFile, task.title)
            runCatching { tempFile.delete() }
            task.localUri = finalUri
            task.status = "completed"
            task.reason = 0
            task.reasonText = ""
            if (task.totalBytes <= 0L) {
                task.totalBytes = task.downloadedBytes.get()
            }
            persistTasks()
        } catch (e: Exception) {
            if (task.cancelled.get()) return
            if (task.paused.get()) {
                task.status = "paused"
                task.reasonText = "Paused"
            } else {
                task.status = "failed"
                task.reasonText = e.message?.take(140) ?: "Download failed"
            }
            persistTasks()
        }
    }

    private fun downloadChunked(task: TaskState, url: String, totalBytes: Long, tempFile: File) {
        val resumeOffset = if (tempFile.exists() && tempFile.length() == totalBytes) {
            // Fresh multi-chunk allocation already exists; restart clean or use single-range resume
            0L
        } else {
            0L
        }
        if (resumeOffset == 0L) {
            task.downloadedBytes.set(0L)
            RandomAccessFile(tempFile, "rw").use { it.setLength(totalBytes) }
        }

        val chunkCount = MAX_CONNECTIONS
        val chunkSize = totalBytes / chunkCount
        val pool = Executors.newFixedThreadPool(chunkCount)
        val futures = (0 until chunkCount).map { idx ->
            val start = idx * chunkSize
            val end = if (idx == chunkCount - 1) totalBytes - 1 else ((idx + 1) * chunkSize) - 1
            pool.submit {
                var conn: HttpURLConnection? = null
                try {
                    conn = openConnection(url, rangeHeader = "bytes=$start-$end")
                    val code = conn.responseCode
                    if (code !in 200..299) {
                        throw IllegalStateException("HTTP $code")
                    }
                    RandomAccessFile(tempFile, "rw").use { raf ->
                        raf.seek(start)
                        conn.inputStream.use { input ->
                            val buf = ByteArray(BUFFER_SIZE)
                            while (!task.cancelled.get() && !task.paused.get()) {
                                val n = input.read(buf)
                                if (n == -1) break
                                raf.write(buf, 0, n)
                                task.downloadedBytes.addAndGet(n.toLong())
                            }
                        }
                    }
                } finally {
                    conn?.disconnect()
                }
            }
        }
        pool.shutdown()
        for (f in futures) {
            f.get()
        }
    }

    private fun downloadSingle(task: TaskState, url: String, tempFile: File) {
        val existing = if (tempFile.exists()) tempFile.length() else 0L
        var conn: HttpURLConnection? = null
        try {
            val useResume = existing > 0L && task.supportsRanges
            conn = openConnection(url, rangeHeader = if (useResume) "bytes=$existing-" else null)
            val code = conn.responseCode
            if (code !in 200..299) {
                throw IllegalStateException("HTTP $code")
            }
            val append = useResume && code == HttpURLConnection.HTTP_PARTIAL
            if (!append) {
                task.downloadedBytes.set(0L)
                if (tempFile.exists()) tempFile.delete()
            } else {
                task.downloadedBytes.set(existing)
            }
            if (task.totalBytes <= 0L && conn.contentLengthLong > 0L) {
                task.totalBytes = conn.contentLengthLong + if (append) existing else 0L
            }
            RandomAccessFile(tempFile, "rw").use { raf ->
                if (append) raf.seek(existing) else raf.setLength(0L)
                conn.inputStream.use { input ->
                    val buf = ByteArray(BUFFER_SIZE)
                    while (!task.cancelled.get() && !task.paused.get()) {
                        val n = input.read(buf)
                        if (n == -1) break
                        raf.write(buf, 0, n)
                        task.downloadedBytes.addAndGet(n.toLong())
                    }
                }
            }
        } finally {
            conn?.disconnect()
        }
    }

    private data class ProbeResult(
        val finalUrl: String,
        val contentLength: Long,
        val acceptRanges: Boolean,
        val suggestedName: String,
    )

    private fun probeUrl(startUrl: String): ProbeResult {
        var current = startUrl
        for (hop in 0 until 8) {
            try {
                val conn = openSingleHop(current, method = "HEAD", rangeHeader = null)
                try {
                    val code = conn.responseCode
                    if (code in listOf(301, 302, 303, 307, 308)) {
                        val loc = conn.getHeaderField("Location") ?: break
                        current = URL(URL(current), loc).toString()
                        continue
                    }
                    if (code !in 200..299) {
                        return probeWithGet(current)
                    }
                    val length = conn.getHeaderField("Content-Length")?.toLongOrNull() ?: -1L
                    val acceptRanges = conn.getHeaderField("Accept-Ranges")?.contains("bytes", ignoreCase = true) == true
                    val dispName = parseContentDisposition(conn.getHeaderField("Content-Disposition"))
                    return ProbeResult(current, length, acceptRanges, dispName)
                } finally {
                    conn.disconnect()
                }
            } catch (_: Exception) {
                return probeWithGet(current)
            }
        }
        return probeWithGet(current)
    }

    private fun probeWithGet(startUrl: String): ProbeResult {
        var current = startUrl
        for (hop in 0 until 8) {
            try {
                val conn = openSingleHop(current, method = "GET", rangeHeader = "bytes=0-0")
                try {
                    val code = conn.responseCode
                    if (code in listOf(301, 302, 303, 307, 308)) {
                        val loc = conn.getHeaderField("Location") ?: break
                        current = URL(URL(current), loc).toString()
                        continue
                    }
                    val contentRange = conn.getHeaderField("Content-Range")
                    val totalFromRange = contentRange?.substringAfterLast('/')?.toLongOrNull() ?: -1L
                    val length = if (totalFromRange > 0L) totalFromRange else (conn.getHeaderField("Content-Length")?.toLongOrNull() ?: -1L)
                    val acceptRanges = code == HttpURLConnection.HTTP_PARTIAL ||
                        conn.getHeaderField("Accept-Ranges")?.contains("bytes", ignoreCase = true) == true
                    val dispName = parseContentDisposition(conn.getHeaderField("Content-Disposition"))
                    return ProbeResult(current, length, acceptRanges, dispName)
                } finally {
                    conn.disconnect()
                }
            } catch (_: Exception) {
                return ProbeResult(current, -1L, false, "")
            }
        }
        return ProbeResult(current, -1L, false, "")
    }

    private fun openConnection(startUrl: String, rangeHeader: String?): HttpURLConnection {
        var current = startUrl
        for (hop in 0 until 8) {
            val conn = openSingleHop(current, method = "GET", rangeHeader = rangeHeader)
            val code = conn.responseCode
            if (code in listOf(301, 302, 303, 307, 308)) {
                val loc = conn.getHeaderField("Location")
                conn.disconnect()
                if (loc.isNullOrBlank()) throw IllegalStateException("Redirect missing location")
                current = URL(URL(current), loc).toString()
                continue
            }
            return conn
        }
        throw IllegalStateException("Too many redirects")
    }

    private fun openSingleHop(url: String, method: String, rangeHeader: String?): HttpURLConnection {
        val conn = (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            instanceFollowRedirects = false
            connectTimeout = 20_000
            readTimeout = 30_000
            setRequestProperty("User-Agent", BROWSER_USER_AGENT)
            setRequestProperty("Accept", "*/*")
            if (!rangeHeader.isNullOrBlank()) {
                setRequestProperty("Range", rangeHeader)
            }
        }
        return conn
    }

    private fun exportToDownloads(tempFile: File, fileName: String): String {
        val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(
            fileName.substringAfterLast('.', "").lowercase(),
        ) ?: "application/octet-stream"

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                put(MediaStore.Downloads.MIME_TYPE, mime)
                put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/IceDragonHub")
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val resolver = context.contentResolver
            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("Could not create file in Downloads")
            resolver.openOutputStream(uri)?.use { out ->
                tempFile.inputStream().use { input -> input.copyTo(out, BUFFER_SIZE) }
            } ?: throw IllegalStateException("Could not write to Downloads")
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return uri.toString()
        }

        val dir = File(
            context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS),
            "IceDragonHub",
        ).apply { mkdirs() }
        val dest = uniqueFile(dir, fileName)
        tempFile.inputStream().use { input ->
            dest.outputStream().use { out -> input.copyTo(out, BUFFER_SIZE) }
        }
        return Uri.fromFile(dest).toString()
    }

    private fun uniqueFile(dir: File, name: String): File {
        var candidate = File(dir, name)
        if (!candidate.exists()) return candidate
        val stem = name.substringBeforeLast('.', name)
        val ext = name.substringAfterLast('.', "")
        var idx = 1
        while (candidate.exists()) {
            val nextName = if (ext.isNotEmpty()) "${stem}_$idx.$ext" else "${stem}_$idx"
            candidate = File(dir, nextName)
            idx++
        }
        return candidate
    }

    private fun normalizeUri(rawUrl: String): Uri? {
        val parsed = runCatching { Uri.parse(rawUrl.trim()).normalizeScheme() }.getOrNull() ?: return null
        val host = parsed.host?.lowercase() ?: return parsed
        if (host != "github.com" && host != "www.github.com") return parsed
        val parts = parsed.pathSegments
        if (parts.size >= 5 && (parts[2] == "blob" || parts[2] == "raw")) {
            val rawPath = "/${parts[0]}/${parts[1]}/${parts.drop(3).joinToString("/")}"
            return Uri.Builder()
                .scheme("https")
                .authority("raw.githubusercontent.com")
                .encodedPath(rawPath)
                .encodedQuery(parsed.encodedQuery)
                .build()
        }
        return parsed
    }

    private fun guessNameFromUri(uri: Uri): String {
        val pathName = uri.lastPathSegment.orEmpty().substringBefore('?')
        if (pathName.isNotBlank() && pathName != "download" && pathName != "dl") return pathName
        return URLUtil.guessFileName(uri.toString(), null, null)
    }

    private fun isGenericName(name: String): Boolean =
        name.isBlank() || name == "download" || name == "download.bin" || name == "dl"

    private fun parseContentDisposition(header: String?): String {
        if (header.isNullOrBlank()) return ""
        val utf8Match = Regex("""filename\*=UTF-8''([^;]+)""", RegexOption.IGNORE_CASE).find(header)
        if (utf8Match != null) {
            return runCatching { Uri.decode(utf8Match.groupValues[1].trim().trim('"')) }.getOrDefault("")
        }
        val plainMatch = Regex("""filename="?([^";]+)"?""", RegexOption.IGNORE_CASE).find(header)
        return plainMatch?.groupValues?.get(1)?.trim().orEmpty()
    }

    private fun sanitizeFileName(raw: String): String =
        raw.map { ch -> if (ch.isLetterOrDigit() || ch in " ._-()") ch else '_' }
            .joinToString("")
            .trim()
            .trim('.')
            .ifBlank { "download" }

    private fun workDir(): File = File(context.filesDir, "icedragon_downloads").apply { mkdirs() }

    @Synchronized
    private fun persistTasks() {
        val arr = JSONArray()
        tasks.values.sortedByDescending { it.id }.take(50).forEach { arr.put(it.toJson()) }
        prefs.edit().putString(TASKS_KEY, arr.toString()).apply()
    }

    private fun loadPersistedTasks() {
        val raw = prefs.getString(TASKS_KEY, null) ?: return
        runCatching {
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) {
                val obj = arr.getJSONObject(i)
                val status = obj.optString("status", "failed")
                val restoredStatus = if (status == "running" || status == "pending") "paused" else status
                val state = TaskState(
                    id = obj.getLong("id"),
                    url = obj.getString("url"),
                    title = obj.optString("title", "download"),
                    status = restoredStatus,
                    reason = obj.optInt("reason", 0),
                    reasonText = if (restoredStatus == "paused" && status != "paused") "Paused on restart" else obj.optString("reasonText", ""),
                    totalBytes = obj.optLong("totalBytes", -1L),
                    downloadedBytes = AtomicLong(obj.optLong("downloadedBytes", 0L)),
                    localUri = obj.optString("localUri", ""),
                    tempFilePath = obj.optString("tempFilePath", ""),
                    supportsRanges = obj.optBoolean("supportsRanges", false),
                )
                tasks[state.id] = state
                if (state.id >= nextId.get()) nextId.set(state.id + 1)
            }
        }
    }

    companion object {
        private const val PREFS_NAME = "icedragon_chunked_downloader"
        private const val TASKS_KEY = "tasks_json"
        private const val MAX_CONNECTIONS = 4
        private const val CHUNK_THRESHOLD = 512 * 1024L
        private const val BUFFER_SIZE = 32 * 1024
        private const val BROWSER_USER_AGENT =
            "Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36"
    }
}
