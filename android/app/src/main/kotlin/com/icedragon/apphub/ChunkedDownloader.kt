package com.icedragon.apphub

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLDecoder
import java.nio.charset.StandardCharsets
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.max
import kotlin.math.min

/**
 * High-speed ABDM / IDM style multi-stream HTTP/HTTPS downloader with:
 * - FIFO queue strictly capped at 3 concurrent downloads by default (configurable in Settings)
 * - Automatic optimal multi-stream threading (up to 12 connections for large Range files)
 * - 128 KB stream reads + 512 KB buffered disk writes + single-pass MediaStore chunk export
 * - Auto https:// normalization, GitHub /blob/ -> /raw/, GET-first probe (S3/GitHub compatible)
 * - HTML <meta refresh> + clickable direct asset link extractor
 * - Accurate auto-categorization (APK, Video, Music, Archive, Docs) & real storage rename/delete
 * - Background Foreground Service + WakeLock sync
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
        var userLockedCategory: Boolean = false,
        var speedBps: Long = 0L,
        var discoveredLinksJson: String = "",
        var sortOrder: Int = 0,
        var scheduledStartMs: Long = 0L,
        var scheduledStopMs: Long = 0L,
        @Transient var forceBypassLimit: Boolean = false,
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
            "sortOrder" to sortOrder,
            "scheduledStartMs" to scheduledStartMs,
            "scheduledStopMs" to scheduledStopMs,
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
            put("userLockedCategory", userLockedCategory)
            put("discoveredLinksJson", discoveredLinksJson)
            put("sortOrder", sortOrder)
            put("scheduledStartMs", scheduledStartMs)
            put("scheduledStopMs", scheduledStopMs)
        }
    }

    private val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val tasks = ConcurrentHashMap<Long, TaskState>()
    private val queueLock = Any()
    private val fifoPendingIds = ArrayDeque<Long>()
    private val nextId = AtomicLong(1_000_000L)
    private val coordinatorPool = Executors.newCachedThreadPool()

    @Volatile
    private var unlimitedConcurrency: Boolean = prefs.getBoolean(KEY_UNLIMITED_CONCURRENCY, false)

    @Volatile
    private var speedLimitKbps: Int = prefs.getInt(KEY_SPEED_LIMIT_KBPS, 0)

    @Volatile
    private var wifiOnly: Boolean = prefs.getBoolean(KEY_WIFI_ONLY, false)

    init {
        System.setProperty("http.maxConnections", "32")
        loadPersistedTasks()
    }

    fun setUnlimitedConcurrency(unlimited: Boolean) {
        unlimitedConcurrency = unlimited
        prefs.edit().putBoolean(KEY_UNLIMITED_CONCURRENCY, unlimited).apply()
        dispatchQueue()
    }

    fun isUnlimitedConcurrency(): Boolean = unlimitedConcurrency

    fun setSpeedLimitKbps(kbps: Int) {
        speedLimitKbps = kbps.coerceAtLeast(0)
        prefs.edit().putInt(KEY_SPEED_LIMIT_KBPS, speedLimitKbps).apply()
    }

    fun getSpeedLimitKbps(): Int = speedLimitKbps

    fun setWifiOnly(enabled: Boolean) {
        wifiOnly = enabled
        prefs.edit().putBoolean(KEY_WIFI_ONLY, enabled).apply()
        if (enabled && !isOnWifi()) {
            pauseAll()
        } else {
            dispatchQueue()
        }
    }

    fun isWifiOnly(): Boolean = wifiOnly

    private fun isOnWifi(): Boolean = runCatching {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val net = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(net) ?: return false
        caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
    }.getOrDefault(false)

    fun maxConcurrentLimit(): Int = if (unlimitedConcurrency) UNLIMITED_CONCURRENT else DEFAULT_CONCURRENT_LIMIT

    fun enqueue(
        rawUrl: String,
        rawTitle: String,
        connections: Int = OPTIMAL_CONNECTIONS,
        category: String = "",
        startImmediately: Boolean = false,
        scheduledStartMs: Long = 0L,
        scheduledStopMs: Long = 0L,
    ): Long? {
        val uri = normalizeUri(rawUrl) ?: return null
        val id = nextId.incrementAndGet()
        val guessed = sanitizeFileName(rawTitle.ifBlank { guessNameFromUri(uri) })
        val explicitCat = category.trim()
        val mime = DownloadStorageHelper.guessMime(guessed)
        val resolvedCat = explicitCat.ifBlank {
            DownloadStorageHelper.autoCategory(guessed, mime, uri.toString())
        }
        val nextSortOrder = (tasks.values.maxOfOrNull { it.sortOrder } ?: -1) + 1
        val initialStatus = if (startImmediately) STATUS_PENDING else STATUS_PAUSED
        val task = TaskState(
            id = id,
            url = uri.toString(),
            title = guessed,
            status = initialStatus,
            totalBytes = -1L,
            downloadedBytes = 0L,
            connections = connections.coerceIn(1, MAX_CONNECTIONS),
            localUri = "",
            reason = "",
            mediaMimeType = mime,
            category = resolvedCat,
            userLockedCategory = explicitCat.isNotEmpty(),
            sortOrder = nextSortOrder,
            scheduledStartMs = scheduledStartMs.coerceAtLeast(0L),
            scheduledStopMs = scheduledStopMs.coerceAtLeast(0L),
        )
        if (!startImmediately) {
            task.pauseFlag.set(true)
        }
        tasks[id] = task
        if (startImmediately) {
            synchronized(queueLock) {
                fifoPendingIds.addLast(id)
            }
        }
        persistTasks()
        if (scheduledStartMs > 0L || scheduledStopMs > 0L) {
            DownloadScheduleManager.setHttpItemSchedule(
                context,
                id,
                scheduledStartMs,
                scheduledStopMs,
                syncTask = false,
            )
        }
        if (startImmediately) {
            dispatchQueue()
        }
        return id
    }

    fun list(): List<Map<String, Any?>> {
        DownloadScheduleManager.processDueSchedulesIfDue(context)
        return tasks.values
            .sortedWith(compareBy<TaskState> { it.sortOrder }.thenBy { it.id })
            .map { it.toMap() }
    }

    fun reorderTasks(orderedIds: List<Long>): Boolean {
        if (orderedIds.isEmpty()) return false
        var idx = 0
        val seen = HashSet<Long>()
        for (id in orderedIds) {
            val t = tasks[id] ?: continue
            if (seen.add(id)) {
                t.sortOrder = idx++
            }
        }
        for (t in tasks.values.sortedWith(compareBy<TaskState> { it.sortOrder }.thenBy { it.id })) {
            if (seen.add(t.id)) {
                t.sortOrder = idx++
            }
        }
        synchronized(queueLock) {
            val sortedPending = fifoPendingIds.sortedWith(
                compareBy<Long> { tasks[it]?.sortOrder ?: Int.MAX_VALUE }.thenBy { it },
            )
            fifoPendingIds.clear()
            fifoPendingIds.addAll(sortedPending)
        }
        persistTasks()
        return true
    }

    fun syncScheduleMetadata(id: Long, startMs: Long, stopMs: Long) {
        val task = tasks[id] ?: return
        task.scheduledStartMs = startMs.coerceAtLeast(0L)
        task.scheduledStopMs = stopMs.coerceAtLeast(0L)
        if (startMs > System.currentTimeMillis() && task.status == STATUS_PENDING) {
            pause(id)
        } else {
            persistTasks()
        }
    }

    fun pause(id: Long): Boolean {
        val task = tasks[id] ?: return false
        task.pauseFlag.set(true)
        task.forceBypassLimit = false
        synchronized(queueLock) {
            fifoPendingIds.remove(id)
        }
        if (task.status == STATUS_RUNNING || task.status == STATUS_PENDING) {
            task.status = STATUS_PAUSED
            task.speedBps = 0L
            persistTasks()
            dispatchQueue()
        }
        return true
    }

    fun pauseAll(): Int {
        var count = 0
        synchronized(queueLock) {
            fifoPendingIds.clear()
        }
        for (task in tasks.values) {
            task.forceBypassLimit = false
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

    fun resume(id: Long, forceBypassLimit: Boolean = false): Boolean {
        val task = tasks[id] ?: return false
        if (task.status == STATUS_SUCCESSFUL) {
            return false
        }
        if (task.status == STATUS_RUNNING) {
            return true
        }
        if (forceBypassLimit) {
            task.forceBypassLimit = true
        }
        task.cancelFlag.set(false)
        task.pauseFlag.set(false)
        task.reason = ""
        task.discoveredLinksJson = ""
        task.speedBps = 0L
        task.scheduledStartMs = 0L
        task.status = STATUS_PENDING
        synchronized(queueLock) {
            if (!fifoPendingIds.contains(id)) {
                fifoPendingIds.addLast(id)
            }
            val sortedPending = fifoPendingIds.sortedWith(
                compareBy<Long> { tasks[it]?.sortOrder ?: Int.MAX_VALUE }.thenBy { it },
            )
            fifoPendingIds.clear()
            fifoPendingIds.addAll(sortedPending)
        }
        persistTasks()
        dispatchQueue()
        return true
    }

    fun resumeAll(): Int {
        var count = 0
        val ordered = tasks.values.sortedWith(compareBy<TaskState> { it.sortOrder }.thenBy { it.id })
        for (task in ordered) {
            if (task.status == STATUS_PAUSED || task.status == STATUS_FAILED) {
                if (resume(task.id, forceBypassLimit = false)) count++
            }
        }
        return count
    }

    fun cancel(id: Long): Boolean {
        val task = tasks[id] ?: return false
        task.cancelFlag.set(true)
        task.forceBypassLimit = false
        task.scheduledStartMs = 0L
        task.scheduledStopMs = 0L
        synchronized(queueLock) {
            fifoPendingIds.remove(id)
        }
        task.status = STATUS_FAILED
        task.speedBps = 0L
        task.reason = "Canceled"
        cleanupTempFiles(id)
        DownloadScheduleManager.clearHttpItemSchedule(context, id, syncTask = false)
        persistTasks()
        dispatchQueue()
        return true
    }

    fun forget(id: Long): Boolean {
        val task = tasks.remove(id) ?: return false
        task.cancelFlag.set(true)
        synchronized(queueLock) {
            fifoPendingIds.remove(id)
        }
        cleanupTempFiles(id)
        DownloadScheduleManager.clearHttpItemSchedule(context, id, syncTask = false)
        persistTasks()
        dispatchQueue()
        return true
    }

    fun deleteWithFile(id: Long): Boolean {
        val task = tasks.remove(id) ?: return false
        task.cancelFlag.set(true)
        synchronized(queueLock) {
            fifoPendingIds.remove(id)
        }
        cleanupTempFiles(id)
        DownloadScheduleManager.clearHttpItemSchedule(context, id, syncTask = false)
        if (task.localUri.isNotBlank()) {
            DownloadStorageHelper.deleteStoredFile(context, task.localUri)
        }
        persistTasks()
        dispatchQueue()
        return true
    }

    fun renameTask(id: Long, newTitleRaw: String): Boolean {
        val task = tasks[id] ?: return false
        var clean = sanitizeFileName(newTitleRaw)
        if (clean.isBlank()) return false

        val oldExt = task.title.substringAfterLast('.', "")
        if (oldExt.isNotBlank() && !clean.contains('.')) {
            clean = "$clean.$oldExt"
        }

        if (task.status == STATUS_SUCCESSFUL && task.localUri.isNotBlank()) {
            task.localUri = DownloadStorageHelper.renameExportedFile(context, task.localUri, clean)
        }

        task.title = clean
        task.mediaMimeType = DownloadStorageHelper.guessMime(clean)
        if (!task.userLockedCategory || task.category == "other") {
            task.category = DownloadStorageHelper.autoCategory(clean, task.mediaMimeType, task.url)
        }
        persistTasks()
        return true
    }

    fun setCategory(id: Long, category: String): Boolean {
        val task = tasks[id] ?: return false
        task.category = category.trim().ifBlank { "other" }
        task.userLockedCategory = true
        persistTasks()
        return true
    }

    private fun dispatchQueue() {
        if (wifiOnly && !isOnWifi()) {
            syncForeground()
            return
        }
        val toStart = mutableListOf<TaskState>()
        synchronized(queueLock) {
            val sortedPending = fifoPendingIds.sortedWith(
                compareBy<Long> { tasks[it]?.sortOrder ?: Int.MAX_VALUE }.thenBy { it },
            )
            fifoPendingIds.clear()
            fifoPendingIds.addAll(sortedPending)

            var activeRunning = tasks.values.count { it.status == STATUS_RUNNING }
            val limit = maxConcurrentLimit()

            // Pass 1: Force-start individual per-file scheduled timers even if activeRunning >= limit
            val forcedIds = fifoPendingIds.filter { id ->
                val t = tasks[id]
                t != null && t.forceBypassLimit && t.status == STATUS_PENDING &&
                    !t.cancelFlag.get() && !t.pauseFlag.get()
            }
            for (fid in forcedIds) {
                fifoPendingIds.remove(fid)
                val task = tasks[fid] ?: continue
                task.status = STATUS_RUNNING
                task.reason = ""
                activeRunning++
                toStart.add(task)
            }

            // Pass 2: Normal top-to-bottom priority queue up to concurrent limit (3 by default)
            while (activeRunning < limit && fifoPendingIds.isNotEmpty()) {
                val nextTaskId = fifoPendingIds.removeFirst()
                val task = tasks[nextTaskId] ?: continue
                if (task.status != STATUS_PENDING || task.cancelFlag.get() || task.pauseFlag.get()) continue
                task.status = STATUS_RUNNING
                task.reason = ""
                activeRunning++
                toStart.add(task)
            }
        }
        if (toStart.isNotEmpty()) {
            persistTasks()
        }
        syncForeground()
        for (task in toStart) {
            coordinatorPool.execute {
                try {
                    runDownload(task)
                } finally {
                    dispatchQueue()
                }
            }
        }
    }

    private fun runDownload(task: TaskState) {
        try {
            val probe = probeUrl(task.url)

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
            if (!task.userLockedCategory) {
                task.category = DownloadStorageHelper.autoCategory(
                    task.title,
                    task.mediaMimeType,
                    probe.finalUrl,
                )
            }
            if (probe.contentLength > 0) {
                task.totalBytes = probe.contentLength
            }
            persistTasks()
            syncForeground()

            val tempDir = workDir()
            val optimalThreads = when {
                !probe.acceptsRanges || probe.contentLength <= CHUNK_THRESHOLD -> 1
                probe.contentLength >= 64L * 1024L * 1024L -> 12
                else -> 8
            }
            task.connections = optimalThreads

            if (optimalThreads > 1) {
                val chunkParts = runCatching { downloadChunked(task, probe, tempDir) }.getOrNull()
                if (chunkParts != null && !task.pauseFlag.get() && !task.cancelFlag.get()) {
                    val finalUri = DownloadStorageHelper.exportChunkFiles(
                        context = context,
                        sources = chunkParts,
                        fileName = task.title,
                        mime = task.mediaMimeType,
                    )
                    cleanupTempFiles(task.id)
                    finishSuccess(task, finalUri)
                    return
                }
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

            // Single-stream fallback (or direct single-stream for non-Range / small files).
            val assembledFile = File(tempDir, "task_${task.id}.part")
            val singleOk = downloadSingle(task, probe, assembledFile)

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
            if (!singleOk || !assembledFile.exists() || assembledFile.length() <= 0L) {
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
            finishSuccess(task, finalUri)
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

    private fun finishSuccess(task: TaskState, finalUri: String) {
        task.localUri = finalUri
        task.totalBytes = max(task.totalBytes, task.downloadedBytes)
        task.speedBps = 0L
        task.forceBypassLimit = false
        task.scheduledStartMs = 0L
        task.scheduledStopMs = 0L
        task.status = STATUS_SUCCESSFUL
        task.reason = ""
        DownloadScheduleManager.clearHttpItemSchedule(context, task.id, syncTask = false)
        persistTasks()
        syncForeground()
    }

    private fun downloadChunked(
        task: TaskState,
        probe: ProbeResult,
        tempDir: File,
    ): List<File>? {
        val total = probe.contentLength
        val count = task.connections.coerceIn(2, MAX_CONNECTIONS)
        val chunkSize = total / count
        val bytesDone = AtomicLong(0L)
        val failedFlag = AtomicBoolean(false)
        val latch = CountDownLatch(count)

        val parts = (0 until count).map { idx ->
            val start = idx * chunkSize
            val end = if (idx == count - 1) total - 1 else ((idx + 1) * chunkSize) - 1
            val partFile = File(tempDir, "task_${task.id}.part$idx")
            Triple(idx, start..end, partFile)
        }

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
                    )
                    try {
                        val code = conn.responseCode
                        if (code !in 200..299 && code != 206) {
                            throw IllegalStateException("HTTP $code")
                        }
                        BufferedOutputStream(
                            FileOutputStream(partFile, already > 0L),
                            CHUNK_WRITE_BUFFER,
                        ).use { bos ->
                            conn.inputStream.use { input ->
                                val buf = ByteArray(BUFFER_SIZE)
                                var lastSync = 0L
                                while (!task.cancelFlag.get() && !task.pauseFlag.get()) {
                                    val read = input.read(buf)
                                    if (read == -1) break
                                    bos.write(buf, 0, read)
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
                            bos.flush()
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
            return null
        }

        for ((_, range, partFile) in parts) {
            val expected = (range.last - range.first) + 1
            if (!partFile.exists() || partFile.length() != expected) {
                return null
            }
        }
        return parts.map { it.third }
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
        )
        var code = conn.responseCode
        if (code == 416 || (code in 400..499 && existing > 0L)) {
            conn.disconnect()
            if (assembledFile.exists()) assembledFile.delete()
            conn = openConnection(probe.finalUrl, null, probe.cookies)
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
            BufferedOutputStream(
                FileOutputStream(assembledFile, append),
                CHUNK_WRITE_BUFFER,
            ).use { bos ->
                conn.inputStream.use { input ->
                    val buf = ByteArray(BUFFER_SIZE)
                    var done = offset
                    var lastFgsSync = 0L
                    var lastPersist = System.currentTimeMillis()
                    while (!task.cancelFlag.get() && !task.pauseFlag.get()) {
                        val read = input.read(buf)
                        if (read == -1) break
                        bos.write(buf, 0, read)
                        done += read
                        task.downloadedBytes = done
                        val now = System.currentTimeMillis()
                        if (now - lastFgsSync > 350L) {
                            lastFgsSync = now
                            speedTracker.sample(done)
                            syncForeground()
                        }
                        if (now - lastPersist > 5_000L) {
                            lastPersist = now
                            persistTasks()
                        }
                    }
                }
                bos.flush()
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

    private fun probeUrl(startUrl: String, depth: Int = 0): ProbeResult {
        if (depth > 3) {
            return ProbeResult(startUrl, -1L, false, "", "", "", error = "Too many HTML redirects")
        }

        val cookies = StringBuilder()

        // Try GET Range 0-0 first so servers rejecting HEAD (S3 presigned URLs, GitHub Releases) work.
        var conn = openConnection(startUrl, "bytes=0-0", cookies.toString(), "GET", cookies)
        var code = conn.responseCode

        if (code in 400..499 || code == 501) {
            conn.disconnect()
            conn = openConnection(startUrl, null, cookies.toString(), "GET", cookies)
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

            val metaTarget = extractMetaRefreshUrl(finalUrl, html)
            if (!metaTarget.isNullOrBlank() && metaTarget != finalUrl) {
                return probeUrl(metaTarget, depth + 1)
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
        method: String = "GET",
        cookieSink: StringBuilder? = null,
    ): HttpURLConnection {
        var current = startUrl
        val cookieJar = StringBuilder(initialCookies)
        for (hop in 0 until 12) {
            val conn = openSingleHop(current, method, rangeHeader, cookieJar.toString())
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
    ): HttpURLConnection {
        val urlObj = URL(targetUrl)
        val conn = urlObj.openConnection() as HttpURLConnection
        conn.requestMethod = method
        conn.instanceFollowRedirects = false
        conn.connectTimeout = 20_000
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

    private inner class SpeedMeter(private val task: TaskState, initialBytes: Long) {
        private var lastTime = System.currentTimeMillis()
        private var lastBytes = initialBytes

        @Synchronized
        fun sample(currentBytes: Long) {
            val now = System.currentTimeMillis()
            val dt = now - lastTime
            val limitKbps = speedLimitKbps
            if (limitKbps > 0 && dt > 0) {
                val delta = max(0L, currentBytes - lastBytes)
                val maxBytesForDt = (limitKbps * 1000L * dt) / 1000L
                if (delta > maxBytesForDt) {
                    val expectedMs = (delta * 1000L) / (limitKbps * 1000L)
                    val sleepMs = (expectedMs - dt).coerceIn(10L, 1200L)
                    runCatching { Thread.sleep(sleepMs) }
                }
            }
            val afterNow = System.currentTimeMillis()
            val afterDt = afterNow - lastTime
            if (afterDt >= 700L) {
                val delta = max(0L, currentBytes - lastBytes)
                task.speedBps = (delta * 1000L) / afterDt
                lastTime = afterNow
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
        val first = active.firstOrNull { it.status == STATUS_RUNNING } ?: active.first()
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
                "DNS / Connection error: host unreachable"
            raw.contains("timed out", ignoreCase = true) ->
                "Connection timed out — try resuming"
            raw.contains("Cleartext", ignoreCase = true) ->
                "Plain HTTP blocked by Android policy"
            else -> raw
        }
    }

    private fun workDir(): File = File(context.filesDir, "icedragon_downloads").apply { mkdirs() }

    private fun persistTasks() {
        val arr = JSONArray()
        tasks.values
            .sortedWith(compareBy<TaskState> { it.sortOrder }.thenBy { it.id })
            .forEach { arr.put(it.toJson()) }
        prefs.edit().putString(TASKS_KEY, arr.toString()).commit()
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
            val url = obj.optString("url")
            val mime = obj.optString("mediaMimeType", DownloadStorageHelper.guessMime(title))
            val savedCat = obj.optString("category", "")
            val cat = if (savedCat.isNotBlank() && savedCat != "other") {
                savedCat
            } else {
                DownloadStorageHelper.autoCategory(title, mime, url)
            }
            val task = TaskState(
                id = id,
                url = url,
                title = title,
                status = status,
                totalBytes = obj.optLong("totalBytes", -1L),
                downloadedBytes = obj.optLong("downloadedBytes", 0L),
                connections = obj.optInt("connections", OPTIMAL_CONNECTIONS),
                localUri = obj.optString("localUri"),
                reason = obj.optString("reason"),
                mediaMimeType = mime,
                category = cat,
                userLockedCategory = obj.optBoolean("userLockedCategory", false),
                discoveredLinksJson = obj.optString("discoveredLinksJson"),
                sortOrder = obj.optInt("sortOrder", i),
                scheduledStartMs = obj.optLong("scheduledStartMs", 0L),
                scheduledStopMs = obj.optLong("scheduledStopMs", 0L),
            )
            if (status == STATUS_PAUSED) {
                task.pauseFlag.set(true)
            }
            tasks[id] = task
        }
        nextId.set(maxId)
    }

    companion object {
        @Volatile
        private var instance: ChunkedDownloader? = null

        fun getInstance(context: Context): ChunkedDownloader =
            instance ?: synchronized(this) {
                instance ?: ChunkedDownloader(context.applicationContext).also { instance = it }
            }

        const val STATUS_PENDING = 1
        const val STATUS_RUNNING = 2
        const val STATUS_PAUSED = 4
        const val STATUS_SUCCESSFUL = 8
        const val STATUS_FAILED = 16

        private const val PREFS_NAME = "icedragon_chunked_downloader"
        private const val TASKS_KEY = "tasks_json"
        private const val KEY_UNLIMITED_CONCURRENCY = "unlimited_concurrency"
        private const val KEY_SPEED_LIMIT_KBPS = "speed_limit_kbps"
        private const val KEY_WIFI_ONLY = "wifi_only"
        private const val DEFAULT_CONCURRENT_LIMIT = 3
        private const val UNLIMITED_CONCURRENT = 64
        private const val OPTIMAL_CONNECTIONS = 8
        private const val MAX_CONNECTIONS = 12
        private const val CHUNK_THRESHOLD = 512 * 1024L
        private const val BUFFER_SIZE = 128 * 1024
        private const val CHUNK_WRITE_BUFFER = 512 * 1024
        private const val BROWSER_USER_AGENT =
            "Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
    }
}
