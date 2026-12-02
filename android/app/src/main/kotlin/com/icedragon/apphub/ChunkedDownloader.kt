package com.icedragon.apphub

import android.content.Context
import android.net.Uri
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.RandomAccessFile
import java.net.Authenticator
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.PasswordAuthentication
import java.net.Proxy
import java.net.URI
import java.net.URL
import java.net.URLDecoder
import java.nio.charset.StandardCharsets
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.max
import kotlin.math.min

/**
 * Multi-connection ABDM / IDM style HTTP/HTTPS downloader with:
 * - Auto https:// normalization + GitHub /blob/ -> /raw/ rewriting
 * - GET-first probe + full fallback to single-stream (works on AWS S3, GitHub Releases, etc.)
 * - <meta http-equiv="refresh"> auto-follow & HTML asset grabber (clickable direct file links)
 * - Auto-categorization (apk, video, audio, archive, document, other) + custom category
 * - Rename before & after queueing / completion
 * - Optional HTTP / SOCKS5 proxy support per-task
 * - Persistent Foreground Service + WakeLock so downloads never drop in background
 * - Delete task + wipe partial/exported files completely from storage
 */
class ChunkedDownloader(private val context: Context) {

    data class TaskState(
        val id: Long,
        var url: String,
        var title: String,
        var status: Int,
        var totalBytes: Long,
        var downloadedBytes: Long,
        var connections: Int,
        var localUri: String,
        var reason: String,
        var mediaMimeType: String,
        var category: String = "other",
        var speedBps: Long = 0L,
        var discoveredLinksJson: String = "",
        var proxySpec: String = "",
        val cancelFlag: AtomicBoolean = AtomicBoolean(false),
        val pauseFlag: AtomicBoolean = AtomicBoolean(false),
    ) {
        fun statusString(): String = when (status) {
            STATUS_PENDING -> "pending"
            STATUS_RUNNING -> "running"
            STATUS_PAUSED -> "paused"
            STATUS_SUCCESSFUL -> "completed"
            else -> "failed"
        }

        fun toMap(): Map<String, Any?> = mapOf(
            "id" to id,
            "title" to title,
            "url" to url,
            "status" to statusString(),
            "totalBytes" to totalBytes,
            "downloadedBytes" to downloadedBytes,
            "localUri" to localUri,
            "reason" to 0,
            "reasonText" to reason,
            "supportsRanges" to (totalBytes > 0L),
            "mediaMimeType" to mediaMimeType,
            "connections" to connections,
            "category" to category,
            "speedBps" to speedBps,
            "discoveredLinksJson" to discoveredLinksJson,
            "proxySpec" to proxySpec,
        )

        fun toJson(): JSONObject = JSONObject().apply {
            put("id", id)
            put("url", url)
            put("title", title)
            put("status", status)
            put("totalBytes", totalBytes)
            put("downloadedBytes", downloadedBytes)
            put("connections", connections)
            put("localUri", localUri)
            put("reason", reason)
            put("mediaMimeType", mediaMimeType)
            put("category", category)
            put("discoveredLinksJson", discoveredLinksJson)
            put("proxySpec", proxySpec)
        }
    }

    private val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val tasks = ConcurrentHashMap<Long, TaskState>()
    private val nextId = AtomicLong(1_000_000L)
    private val coordinatorPool = Executors.newCachedThreadPool()

    init {
        loadPersistedTasks()
    }

    fun enqueue(
        rawUrl: String,
        rawTitle: String,
        connections: Int = DEFAULT_CONNECTIONS,
        category: String = "",
        proxySpec: String = "",
    ): Long? {
        val uri = normalizeUri(rawUrl) ?: return null
        val id = nextId.incrementAndGet()
        val guessed = sanitizeFileName(rawTitle.ifBlank { guessNameFromUri(uri) })
        val resolvedCat = category.trim().ifBlank {
            DownloadStorageHelper.autoCategory(guessed)
        }
        val task = TaskState(
            id = id,
            url = uri.toString(),
            title = guessed,
            status = STATUS_PENDING,
            totalBytes = -1L,
            downloadedBytes = 0L,
            connections = connections.coerceIn(1, MAX_CONNECTIONS),
            localUri = "",
            reason = "",
            mediaMimeType = DownloadStorageHelper.guessMime(guessed),
            category = resolvedCat,
            proxySpec = proxySpec.trim(),
        )
        tasks[id] = task
        persistTasks()
        syncForeground()
        coordinatorPool.execute { runDownload(task) }
        return id
    }

    fun list(): List<Map<String, Any?>> =
        tasks.values.sortedByDescending { it.id }.map { it.toMap() }

    fun pause(id: Long): Boolean {
        val task = tasks[id] ?: return false
        task.pauseFlag.set(true)
        if (task.status == STATUS_RUNNING || task.status == STATUS_PENDING) {
            task.status = STATUS_PAUSED
            task.speedBps = 0L
            persistTasks()
            syncForeground()
        }
        return true
    }

    fun pauseAll(): Int {
        var count = 0
        for (task in tasks.values) {
            if (task.status == STATUS_RUNNING || task.status == STATUS_PENDING) {
                task.pauseFlag.set(true)
                task.status = STATUS_PAUSED
                task.speedBps = 0L
                count++
            }
        }
        if (count > 0) {
            persistTasks()
            syncForeground()
        }
        return count
    }

    fun resume(id: Long): Boolean {
        val task = tasks[id] ?: return false
        if (task.status == STATUS_RUNNING || task.status == STATUS_SUCCESSFUL) return false
        task.cancelFlag.set(false)
        task.pauseFlag.set(false)
        task.reason = ""
        task.discoveredLinksJson = ""
        task.speedBps = 0L
        task.status = STATUS_PENDING
        persistTasks()
        syncForeground()
        coordinatorPool.execute { runDownload(task) }
        return true
    }

    fun resumeAll(): Int {
        var count = 0
        for (task in tasks.values.sortedBy { it.id }) {
            if (task.status == STATUS_PAUSED || task.status == STATUS_FAILED) {
                if (resume(task.id)) count++
            }
        }
        return count
    }

    fun cancel(id: Long): Boolean {
        val task = tasks[id] ?: return false
        task.cancelFlag.set(true)
        task.status = STATUS_FAILED
        task.speedBps = 0L
        task.reason = "Canceled"
        cleanupTempFiles(id)
        persistTasks()
        syncForeground()
        return true
    }

    fun forget(id: Long): Boolean {
        val task = tasks.remove(id) ?: return false
        task.cancelFlag.set(true)
        cleanupTempFiles(id)
        persistTasks()
        syncForeground()
        return true
    }

    /** Removes task from queue AND wipes partial chunks / completed file from storage. */
    fun deleteWithFile(id: Long): Boolean {
        val task = tasks.remove(id) ?: return false
        task.cancelFlag.set(true)
        cleanupTempFiles(id)
        if (task.localUri.isNotBlank()) {
            DownloadStorageHelper.deleteStoredFile(context, task.localUri)
        }
        persistTasks()
        syncForeground()
        return true
    }

    fun renameTask(id: Long, newTitleRaw: String): Boolean {
        val task = tasks[id] ?: return false
        var clean = sanitizeFileName(newTitleRaw)
        if (clean.isBlank()) return false

        // Preserve original file extension when user enters name without extension.
        val oldExt = task.title.substringAfterLast('.', "")
        if (oldExt.isNotBlank() && !clean.contains('.')) {
            clean = "$clean.$oldExt"
        }

        // If already downloaded on filesystem or MediaStore, rename the stored file too.
        if (task.status == STATUS_SUCCESSFUL && task.localUri.isNotBlank()) {
            runCatching {
                val uri = Uri.parse(task.localUri)
                if (uri.scheme == "file" && uri.path != null) {
                    val oldFile = File(uri.path!!)
                    if (oldFile.exists()) {
                        val dest = DownloadStorageHelper.uniqueFile(oldFile.parentFile!!, clean)
                        if (oldFile.renameTo(dest)) {
                            task.localUri = Uri.fromFile(dest).toString()
                        }
                    }
                } else if (uri.scheme == "content" &&
                    android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.Q
                ) {
                    val values = android.content.ContentValues().apply {
                        put(android.provider.MediaStore.Downloads.DISPLAY_NAME, clean)
                    }
                    context.contentResolver.update(uri, values, null, null)
                }
            }
        }

        task.title = clean
        task.mediaMimeType = DownloadStorageHelper.guessMime(clean)
        if (task.category.isBlank() || task.category == DownloadStorageHelper.autoCategory(task.title)) {
            task.category = DownloadStorageHelper.autoCategory(clean, task.mediaMimeType)
        }
        persistTasks()
        return true
    }

    fun setCategory(id: Long, category: String): Boolean {
        val task = tasks[id] ?: return false
        task.category = category.trim().ifBlank { "other" }
        persistTasks()
        return true
    }

    private fun runDownload(task: TaskState) {
        try {
            task.status = STATUS_RUNNING
            task.reason = ""
            persistTasks()
            syncForeground()

            val probe = probeUrl(task.url, task.proxySpec)

            if (probe.htmlLinksJson.isNotBlank()) {
                task.status = STATUS_FAILED
                task.speedBps = 0L
                task.discoveredLinksJson = probe.htmlLinksJson
                task.reason = "Webpage URL detected — pick an extracted download link below"
                persistTasks()
                syncForeground()
                return
            }

            if (probe.error != null) {
                task.status = STATUS_FAILED
                task.speedBps = 0L
                task.reason = probe.error
                persistTasks()
                syncForeground()
                return
            }

            task.url = probe.finalUrl
            if (isGenericName(task.title) && probe.suggestedFileName.isNotBlank()) {
                task.title = sanitizeFileName(probe.suggestedFileName)
            } else {
                // Keep user custom filename, but adopt server extension if custom title had none.
                val srvExt = probe.suggestedFileName.substringAfterLast('.', "")
                if (srvExt.isNotBlank() && !task.title.contains('.')) {
                    task.title = sanitizeFileName("${task.title}.$srvExt")
                }
            }
            if (probe.contentType.isNotBlank() && !probe.contentType.startsWith("text/html")) {
                task.mediaMimeType = probe.contentType
            } else {
                task.mediaMimeType = DownloadStorageHelper.guessMime(task.title)
            }
            if (task.category == "other" || task.category.isBlank()) {
                task.category = DownloadStorageHelper.autoCategory(task.title, task.mediaMimeType)
            }
            if (probe.contentLength > 0) {
                task.totalBytes = probe.contentLength
            }
            persistTasks()
            syncForeground()

            val tempDir = workDir()
            val assembledFile = File(tempDir, "task_${task.id}.part")

            val useChunked = probe.acceptsRanges &&
                probe.contentLength > CHUNK_THRESHOLD &&
                task.connections > 1

            var completed = if (useChunked) {
                runCatching { downloadChunked(task, probe, assembledFile) }.getOrElse { false }
            } else {
                false
            }

            // Automatic single-stream fallback when multi-chunk is paused/failed or unsupported.
            if (!completed && !task.pauseFlag.get() && !task.cancelFlag.get()) {
                completed = downloadSingle(task, probe, assembledFile)
            }

            if (task.cancelFlag.get()) {
                cleanupTempFiles(task.id)
                task.speedBps = 0L
                return
            }
            if (task.pauseFlag.get()) {
                task.status = STATUS_PAUSED
                task.speedBps = 0L
                persistTasks()
                syncForeground()
                return
            }

            if (!completed || !assembledFile.exists() || assembledFile.length() <= 0L) {
                task.status = STATUS_FAILED
                task.speedBps = 0L
                if (task.reason.isBlank()) {
                    task.reason = "Download did not complete"
                }
                persistTasks()
                syncForeground()
                return
            }

            val finalUri = DownloadStorageHelper.exportFile(
                context = context,
                source = assembledFile,
                fileName = task.title,
                mime = task.mediaMimeType,
            )
            cleanupTempFiles(task.id)
            task.localUri = finalUri
            task.totalBytes = max(task.totalBytes, task.downloadedBytes)
            task.speedBps = 0L
            task.status = STATUS_SUCCESSFUL
            task.reason = ""
            persistTasks()
            syncForeground()
        } catch (t: Throwable) {
            if (!task.pauseFlag.get() && !task.cancelFlag.get()) {
                task.status = STATUS_FAILED
                task.speedBps = 0L
                task.reason = friendlyNetworkError(t)
                persistTasks()
                syncForeground()
            }
        }
    }

    private fun downloadChunked(
        task: TaskState,
        probe: ProbeResult,
        assembledFile: File,
    ): Boolean {
        val total = probe.contentLength
        val count = task.connections.coerceIn(2, MAX_CONNECTIONS)
        val chunkSize = total / count
        val bytesDone = AtomicLong(0L)
        val failedFlag = AtomicBoolean(false)
        val latch = CountDownLatch(count)
        val tempDir = workDir()

        val parts = (0 until count).map { idx ->
            val start = idx * chunkSize
            val end = if (idx == count - 1) total - 1 else ((idx + 1) * chunkSize) - 1
            val partFile = File(tempDir, "task_${task.id}.part$idx")
            Triple(idx, start..end, partFile)
        }

        // Pre-seed already downloaded bytes when resuming a chunked transfer.
        for ((_, range, partFile) in parts) {
            if (partFile.exists()) {
                val expected = (range.last - range.first) + 1
                bytesDone.addAndGet(min(partFile.length(), expected))
            }
        }
        task.downloadedBytes = bytesDone.get()

        val speedTracker = SpeedMeter(task, bytesDone.get())
        val workerPool = Executors.newFixedThreadPool(count)
        for ((_, range, partFile) in parts) {
            workerPool.execute {
                try {
                    val already = if (partFile.exists()) partFile.length() else 0L
                    val currentStart = range.first + already
                    if (currentStart > range.last) return@execute

                    val conn = openConnection(
                        probe.finalUrl,
                        "bytes=$currentStart-${range.last}",
                        probe.cookies,
                        task.proxySpec,
                    )
                    try {
                        val code = conn.responseCode
                        if (code !in 200..299 && code != 206) {
                            throw IllegalStateException("HTTP $code")
                        }
                        RandomAccessFile(partFile, "rw").use { raf ->
                            raf.seek(already)
                            conn.inputStream.use { input ->
                                val buf = ByteArray(BUFFER_SIZE)
                                var lastSync = 0L
                                while (!task.cancelFlag.get() && !task.pauseFlag.get()) {
                                    val read = input.read(buf)
                                    if (read == -1) break
                                    raf.write(buf, 0, read)
                                    val totalNow = bytesDone.addAndGet(read.toLong())
                                    task.downloadedBytes = totalNow
                                    val now = System.currentTimeMillis()
                                    if (now - lastSync > 350L) {
                                        lastSync = now
                                        speedTracker.sample(totalNow)
                                        syncForeground()
                                    }
                                }
                            }
                        }
                    } finally {
                        conn.disconnect()
                    }
                } catch (t: Throwable) {
                    if (!task.pauseFlag.get() && !task.cancelFlag.get()) {
                        task.reason = friendlyNetworkError(t)
                        failedFlag.set(true)
                    }
                } finally {
                    latch.countDown()
                }
            }
        }

        latch.await(4, TimeUnit.HOURS)
        workerPool.shutdownNow()

        if (task.cancelFlag.get() || task.pauseFlag.get() || failedFlag.get()) {
            return false
        }

        // Merge verified chunks sequentially.
        assembledFile.outputStream().use { out ->
            for ((_, range, partFile) in parts) {
                val expected = (range.last - range.first) + 1
                if (!partFile.exists() || partFile.length() != expected) {
                    return false
                }
                partFile.inputStream().use { input -> input.copyTo(out, BUFFER_SIZE) }
            }
        }
        parts.forEach { it.third.delete() }
        return true
    }

    private fun downloadSingle(
        task: TaskState,
        probe: ProbeResult,
        assembledFile: File,
    ): Boolean {
        val existing = if (assembledFile.exists()) assembledFile.length() else 0L
        var conn = openConnection(
            probe.finalUrl,
            if (existing > 0L && probe.acceptsRanges) "bytes=$existing-" else null,
            probe.cookies,
            task.proxySpec,
        )
        var code = conn.responseCode
        if (code == 416 || (code in 400..499 && existing > 0L)) {
            conn.disconnect()
            if (assembledFile.exists()) assembledFile.delete()
            conn = openConnection(probe.finalUrl, null, probe.cookies, task.proxySpec)
            code = conn.responseCode
        }

        if (code !in 200..299 && code != 206) {
            task.reason = "HTTP $code (${conn.responseMessage ?: "Error"})"
            conn.disconnect()
            return false
        }

        val cType = conn.contentType?.substringBefore(';')?.trim()?.lowercase().orEmpty()
        if (cType == "text/html") {
            val html = runCatching {
                val bytes = conn.inputStream.use { it.readBytes().take(262_144).toByteArray() }
                String(bytes, StandardCharsets.UTF_8)
            }.getOrDefault("")
            conn.disconnect()
            val links = extractDownloadableLinksFromHtml(probe.finalUrl, html)
            if (links.isNotEmpty()) {
                task.discoveredLinksJson = links
                task.reason = "Webpage URL detected — pick an extracted download link below"
            } else {
                task.reason = "Server returned a webpage instead of a direct downloadable file"
            }
            return false
        }

        val append = code == 206 && existing > 0L
        if (!append && assembledFile.exists()) {
            assembledFile.delete()
        }
        val offset = if (append) existing else 0L
        val reportedLen = conn.contentLengthLong
        if (reportedLen > 0L) {
            task.totalBytes = offset + reportedLen
        }
        task.downloadedBytes = offset
        val speedTracker = SpeedMeter(task, offset)

        try {
            RandomAccessFile(assembledFile, "rw").use { raf ->
                if (append) raf.seek(offset)
                conn.inputStream.use { input ->
                    val buf = ByteArray(BUFFER_SIZE)
                    var done = offset
                    var lastPersist = 0L
                    while (!task.cancelFlag.get() && !task.pauseFlag.get()) {
                        val read = input.read(buf)
                        if (read == -1) break
                        raf.write(buf, 0, read)
                        done += read
                        task.downloadedBytes = done
                        val now = System.currentTimeMillis()
                        if (now - lastPersist > 450L) {
                            lastPersist = now
                            speedTracker.sample(done)
                            persistTasks()
                            syncForeground()
                        }
                    }
                }
            }
        } finally {
            conn.disconnect()
        }
        return !task.cancelFlag.get() && !task.pauseFlag.get()
    }

    private data class ProbeResult(
        val finalUrl: String,
        val contentLength: Long,
        val acceptsRanges: Boolean,
        val contentType: String,
        val suggestedFileName: String,
        val cookies: String,
        val htmlLinksJson: String = "",
        val error: String? = null,
    )

    private fun probeUrl(startUrl: String, proxySpec: String, depth: Int = 0): ProbeResult {
        if (depth > 3) {
            return ProbeResult(startUrl, -1L, false, "", "", "", error = "Too many HTML redirects")
        }

        val cookies = StringBuilder()

        // Try GET Range 0-0 first so servers that reject HEAD (GitHub S3 presigned URLs, PHP scripts, etc.) work cleanly.
        var conn = openConnection(startUrl, "bytes=0-0", cookies.toString(), proxySpec, "GET", cookies)
        var code = conn.responseCode

        if (code in 400..499 || code == 501) {
            conn.disconnect()
            // Retry clean GET without Range header (CDNs/reverse proxies sometimes reject Range).
            conn = openConnection(startUrl, null, cookies.toString(), proxySpec, "GET", cookies)
            code = conn.responseCode
        }

        if (code !in 200..299 && code != 206) {
            val msg = conn.responseMessage ?: ""
            conn.disconnect()
            return ProbeResult(startUrl, -1L, false, "", "", "", error = "HTTP $code $msg".trim())
        }

        val finalUrl = conn.url.toString()
        val contentType = conn.contentType?.substringBefore(';')?.trim()?.lowercase().orEmpty()
        val disposition = conn.getHeaderField("Content-Disposition")
        val contentRange = conn.getHeaderField("Content-Range")
        val acceptRangesHeader = conn.getHeaderField("Accept-Ranges").orEmpty()
        val rawLength = conn.contentLengthLong

        if (contentType == "text/html") {
            val html = runCatching {
                conn.inputStream.use { input ->
                    val maxBytes = 262_144
                    val buffer = ByteArray(8192)
                    val out = java.io.ByteArrayOutputStream()
                    while (out.size() < maxBytes) {
                        val n = input.read(buffer)
                        if (n <= 0) break
                        out.write(buffer, 0, n)
                    }
                    out.toString(StandardCharsets.UTF_8.name())
                }
            }.getOrDefault("")
            conn.disconnect()

            // Auto-follow <meta http-equiv="refresh" content="...;url=...">
            val metaTarget = extractMetaRefreshUrl(finalUrl, html)
            if (!metaTarget.isNullOrBlank() && metaTarget != finalUrl) {
                return probeUrl(metaTarget, proxySpec, depth + 1)
            }

            val linksJson = extractDownloadableLinksFromHtml(finalUrl, html)
            return ProbeResult(
                finalUrl = finalUrl,
                contentLength = -1L,
                acceptsRanges = false,
                contentType = "text/html",
                suggestedFileName = "",
                cookies = cookies.toString(),
                htmlLinksJson = linksJson,
                error = if (linksJson.isBlank()) {
                    "This link points to a webpage, not a direct file"
                } else {
                    null
                },
            )
        }

        conn.disconnect()

        val totalFromRange = contentRange?.substringAfterLast('/')?.trim()?.toLongOrNull() ?: -1L
        val length = when {
            totalFromRange > 0L -> totalFromRange
            code != 206 && rawLength > 0L -> rawLength
            else -> -1L
        }
        val acceptsRanges = (code == 206 || acceptRangesHeader.contains("bytes", ignoreCase = true)) && length > 0L

        val nameFromDisp = parseContentDisposition(disposition)
        val uriName = runCatching { guessNameFromUri(Uri.parse(finalUrl)) }.getOrDefault("download")
        val suggested = nameFromDisp.ifBlank { uriName }

        return ProbeResult(
            finalUrl = finalUrl,
            contentLength = length,
            acceptsRanges = acceptsRanges,
            contentType = contentType,
            suggestedFileName = suggested,
            cookies = cookies.toString(),
        )
    }

    private fun extractMetaRefreshUrl(baseUrl: String, html: String): String? {
        val metaRegex = Regex(
            """<meta[^>]*http-equiv\s*=\s*['"]?refresh['"]?[^>]*content\s*=\s*['"][^'"]*url\s*=\s*([^'">\s]+)""",
            RegexOption.IGNORE_CASE,
        )
        val raw = metaRegex.find(html)?.groupValues?.getOrNull(1)?.trim() ?: return null
        return runCatching { URI(baseUrl).resolve(raw).toString() }.getOrNull()
    }

    private fun extractDownloadableLinksFromHtml(baseUrl: String, html: String): String {
        val hrefRegex = Regex("""(?:href|src)\s*=\s*["']([^"']+)["']""", RegexOption.IGNORE_CASE)
        val extRegex = Regex(
            """\.(apk|xapk|apks|zip|rar|7z|tar\.gz|tgz|mp4|mkv|webm|mp3|m4a|pdf|exe|dmg|iso|deb)(\?.*)?$""",
            RegexOption.IGNORE_CASE,
        )
        val seen = linkedSetOf<String>()
        val items = JSONArray()
        for (match in hrefRegex.findAll(html)) {
            val rawHref = match.groupValues.getOrNull(1)?.trim().orEmpty()
            if (rawHref.isEmpty() || rawHref.startsWith("#") || rawHref.startsWith("javascript:")) continue
            val resolved = runCatching { URI(baseUrl).resolve(rawHref).toString() }.getOrNull() ?: continue
            val isDirectRelease = resolved.contains("/releases/download/", ignoreCase = true) ||
                resolved.contains("raw.githubusercontent.com", ignoreCase = true)
            if (!extRegex.containsMatchIn(resolved) && !isDirectRelease) continue
            if (!seen.add(resolved)) continue

            val title = runCatching { guessNameFromUri(Uri.parse(resolved)) }.getOrDefault(resolved)
            items.put(JSONObject().apply {
                put("title", title)
                put("url", resolved)
            })
            if (items.length() >= 15) break
        }
        return if (items.length() > 0) items.toString() else ""
    }

    private fun openConnection(
        startUrl: String,
        rangeHeader: String?,
        initialCookies: String,
        proxySpec: String,
        method: String = "GET",
        cookieSink: StringBuilder? = null,
    ): HttpURLConnection {
        var current = startUrl
        val cookieJar = StringBuilder(initialCookies)
        for (hop in 0 until 12) {
            val conn = openSingleHop(current, method, rangeHeader, cookieJar.toString(), proxySpec)
            collectCookies(conn, cookieJar)
            if (cookieSink != null) {
                cookieSink.setLength(0)
                cookieSink.append(cookieJar)
            }
            val code = conn.responseCode
            if (code in listOf(301, 302, 303, 307, 308)) {
                val loc = conn.getHeaderField("Location")
                conn.disconnect()
                if (loc.isNullOrBlank()) throw IllegalStateException("Redirect without location")
                current = URI(current).resolve(loc).toString()
                continue
            }
            return conn
        }
        throw IllegalStateException("Too many redirects")
    }

    private fun openSingleHop(
        targetUrl: String,
        method: String,
        rangeHeader: String?,
        cookies: String,
        proxySpec: String,
    ): HttpURLConnection {
        val urlObj = URL(targetUrl)
        val javaProxy = parseJavaProxy(proxySpec)
        val conn = (if (javaProxy != null) urlObj.openConnection(javaProxy) else urlObj.openConnection())
            as HttpURLConnection
        conn.requestMethod = method
        conn.instanceFollowRedirects = false
        conn.connectTimeout = 25_000
        conn.readTimeout = 40_000
        conn.useCaches = false
        conn.setRequestProperty("User-Agent", BROWSER_USER_AGENT)
        conn.setRequestProperty("Accept", "*/*")
        conn.setRequestProperty("Accept-Language", "en-US,en;q=0.9,fa;q=0.8")
        conn.setRequestProperty("Referer", "${urlObj.protocol}://${urlObj.host}/")
        if (cookies.isNotBlank()) conn.setRequestProperty("Cookie", cookies)
        if (!rangeHeader.isNullOrBlank()) conn.setRequestProperty("Range", rangeHeader)
        return conn
    }

    private fun parseJavaProxy(spec: String): Proxy? {
        if (spec.isBlank()) return null
        val uri = runCatching { URI(if ("://" in spec) spec else "socks5://$spec") }.getOrNull() ?: return null
        val host = uri.host ?: return null
        val port = if (uri.port > 0) uri.port else return null
        val scheme = uri.scheme?.lowercase().orEmpty()
        val type = when {
            scheme.startsWith("socks") -> Proxy.Type.SOCKS
            scheme.startsWith("http") -> Proxy.Type.HTTP
            else -> return null
        }
        val userInfo = uri.userInfo
        if (!userInfo.isNullOrBlank()) {
            val parts = userInfo.split(':', limit = 2)
            val user = URLDecoder.decode(parts[0], "UTF-8")
            val pass = if (parts.size > 1) URLDecoder.decode(parts[1], "UTF-8") else ""
            Authenticator.setDefault(object : Authenticator() {
                override fun getPasswordAuthentication(): PasswordAuthentication? {
                    if (requestingHost.equals(host, ignoreCase = true) && requestingPort == port) {
                        return PasswordAuthentication(user, pass.toCharArray())
                    }
                    return null
                }
            })
        }
        return Proxy(type, InetSocketAddress(host, port))
    }

    private fun collectCookies(conn: HttpURLConnection, jar: StringBuilder) {
        val headers = conn.headerFields ?: return
        val values = headers.entries
            .filter { it.key.equals("Set-Cookie", ignoreCase = true) }
            .flatMap { it.value }
        for (raw in values) {
            val pair = raw.substringBefore(';').trim()
            if (pair.isNotBlank()) {
                if (jar.isNotEmpty()) jar.append("; ")
                jar.append(pair)
            }
        }
    }

    private class SpeedMeter(private val task: TaskState, initialBytes: Long) {
        private var lastTime = System.currentTimeMillis()
        private var lastBytes = initialBytes

        @Synchronized
        fun sample(currentBytes: Long) {
            val now = System.currentTimeMillis()
            val dt = now - lastTime
            if (dt >= 700L) {
                val delta = max(0L, currentBytes - lastBytes)
                task.speedBps = (delta * 1000L) / dt
                lastTime = now
                lastBytes = currentBytes
            }
        }
    }

    private fun syncForeground() {
        val active = tasks.values.filter { it.status == STATUS_RUNNING || it.status == STATUS_PENDING }
        if (active.isEmpty()) {
            DownloadForegroundService.updateSource(context, "http", 0)
            return
        }
        val first = active.first()
        val pct = if (first.totalBytes > 0L) {
            ((first.downloadedBytes * 100L) / first.totalBytes).toInt().coerceIn(0, 100)
        } else {
            -1
        }
        DownloadForegroundService.updateSource(context, "http", active.size, first.title, pct)
    }

    private fun cleanupTempFiles(id: Long) {
        workDir().listFiles()?.forEach { file ->
            if (file.name.startsWith("task_${id}.part")) {
                file.delete()
            }
        }
    }

    private fun normalizeUri(rawUrl: String): Uri? {
        var trimmed = rawUrl.trim()
        if (trimmed.isEmpty()) return null
        if (!trimmed.contains("://")) {
            trimmed = if (trimmed.contains('.')) "https://$trimmed" else return null
        }
        // Automatically rewrite GitHub /blob/ links to direct /raw/ download URLs.
        if (trimmed.contains("github.com/", ignoreCase = true) && trimmed.contains("/blob/")) {
            trimmed = trimmed.replaceFirst("/blob/", "/raw/")
        }
        val uri = runCatching { Uri.parse(trimmed) }.getOrNull() ?: return null
        val scheme = uri.scheme?.lowercase() ?: return null
        if (scheme != "http" && scheme != "https") return null
        if (uri.host.isNullOrBlank()) return null
        return uri
    }

    private fun guessNameFromUri(uri: Uri): String {
        val seg = uri.lastPathSegment?.trim().orEmpty()
        return seg.ifBlank { "download_${System.currentTimeMillis()}" }
    }

    private fun isGenericName(name: String): Boolean =
        name.startsWith("download") || name.isBlank()

    private fun parseContentDisposition(header: String?): String {
        if (header.isNullOrBlank()) return ""
        val utf8 = Regex("filename\\*=UTF-8''([^;]+)", RegexOption.IGNORE_CASE).find(header)
        if (utf8 != null) {
            return runCatching { URLDecoder.decode(utf8.groupValues[1], "UTF-8") }.getOrDefault("")
        }
        val basic = Regex("filename=\"?([^\";]+)\"?", RegexOption.IGNORE_CASE).find(header)
        return basic?.groupValues?.getOrNull(1)?.trim().orEmpty()
    }

    private fun sanitizeFileName(raw: String): String =
        raw.map { ch ->
            when {
                ch.code < 0x20 || ch in "\\/:*?\"<>|" -> '_'
                else -> ch
            }
        }.joinToString("").trim().trim('.').ifBlank { "download" }

    private fun friendlyNetworkError(t: Throwable): String {
        val raw = t.message ?: t.javaClass.simpleName
        return when {
            raw.contains("Unable to resolve host", ignoreCase = true) ->
                "DNS / Connection error: host unreachable (try VPN/proxy or check internet)"
            raw.contains("timed out", ignoreCase = true) ->
                "Connection timed out — try resuming or enabling proxy"
            raw.contains("Cleartext", ignoreCase = true) ->
                "Plain HTTP blocked by Android policy"
            else -> raw
        }
    }

    private fun workDir(): File = File(context.filesDir, "icedragon_downloads").apply { mkdirs() }

    private fun persistTasks() {
        val arr = JSONArray()
        tasks.values.sortedBy { it.id }.forEach { arr.put(it.toJson()) }
        prefs.edit().putString(TASKS_KEY, arr.toString()).apply()
    }

    private fun loadPersistedTasks() {
        val raw = prefs.getString(TASKS_KEY, null) ?: return
        val arr = runCatching { JSONArray(raw) }.getOrNull() ?: return
        var maxId = 1_000_000L
        for (i in 0 until arr.length()) {
            val obj = arr.optJSONObject(i) ?: continue
            val id = obj.optLong("id")
            if (id > maxId) maxId = id
            val status = obj.optInt("status", STATUS_PAUSED).let {
                if (it == STATUS_RUNNING || it == STATUS_PENDING) STATUS_PAUSED else it
            }
            val title = obj.optString("title", "download")
            val mime = obj.optString("mediaMimeType", DownloadStorageHelper.guessMime(title))
            tasks[id] = TaskState(
                id = id,
                url = obj.optString("url"),
                title = title,
                status = status,
                totalBytes = obj.optLong("totalBytes", -1L),
                downloadedBytes = obj.optLong("downloadedBytes", 0L),
                connections = obj.optInt("connections", DEFAULT_CONNECTIONS),
                localUri = obj.optString("localUri"),
                reason = obj.optString("reason"),
                mediaMimeType = mime,
                category = obj.optString("category", DownloadStorageHelper.autoCategory(title, mime)),
                discoveredLinksJson = obj.optString("discoveredLinksJson"),
                proxySpec = obj.optString("proxySpec"),
            )
        }
        nextId.set(maxId)
    }

    companion object {
        const val STATUS_PENDING = 1
        const val STATUS_RUNNING = 2
        const val STATUS_PAUSED = 4
        const val STATUS_SUCCESSFUL = 8
        const val STATUS_FAILED = 16

        private const val PREFS_NAME = "icedragon_chunked_downloader"
        private const val TASKS_KEY = "tasks_json"
        private const val DEFAULT_CONNECTIONS = 4
        private const val MAX_CONNECTIONS = 16
        private const val CHUNK_THRESHOLD = 256 * 1024L
        private const val BUFFER_SIZE = 32 * 1024
        private const val BROWSER_USER_AGENT =
            "Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
    }
}
