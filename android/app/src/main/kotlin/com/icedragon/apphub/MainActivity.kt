package com.icedragon.apphub

import android.app.ActivityManager
import android.app.AppOpsManager
import android.app.DownloadManager
import android.app.usage.StorageStatsManager
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.StatFs
import android.os.storage.StorageManager
import android.provider.MediaStore
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.webkit.MimeTypeMap
import android.webkit.URLUtil
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.Result
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.KeyStore
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    private val worker = Executors.newFixedThreadPool(8)
    private val main = Handler(Looper.getMainLooper())
    private var pendingUninstall: Pair<String, Result>? = null
    private var pendingMediaPermResult: Result? = null
    private var pendingSharedText: String? = null
    private var appHubChannel: MethodChannel? = null
    private val chunkedDownloader by lazy { ChunkedDownloader.getInstance(applicationContext) }
    private val telegramTd by lazy { TelegramTdManager.getInstance(applicationContext) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        captureSharedText(intent)
        runCatching { DownloadScheduleManager.armNextAlarm(applicationContext) }
    }

    override fun onResume() {
        super.onResume()
        worker.execute {
            runCatching { DownloadScheduleManager.processDueSchedules(applicationContext) }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        captureSharedText(intent, notifyFlutter = true)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        DownloadForegroundService.actionListener = { action ->
            when (action) {
                DownloadForegroundService.ACTION_PAUSE_ALL -> {
                    chunkedDownloader.pauseAll()
                    telegramTd.pauseAllTg()
                }
                DownloadForegroundService.ACTION_RESUME_ALL -> chunkedDownloader.resumeAll()
            }
        }
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "icedragon.apphub/android")
        appHubChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "dataDir" -> result.success(filesDir.absolutePath)
                "takeSharedText" -> {
                    result.success(pendingSharedText)
                    pendingSharedText = null
                }
                "downloadEnqueue" -> {
                    maybeRequestNotificationPermission()
                    val url = call.argument<String>("url") ?: ""
                    val title = call.argument<String>("title") ?: ""
                    val connections = call.argument<Number>("connections")?.toInt() ?: 8
                    val category = call.argument<String>("category") ?: ""
                    val startImmediately = call.argument<Boolean>("startImmediately") ?: false
                    val scheduledStartMs = call.argument<Number>("scheduledStartMs")?.toLong() ?: 0L
                    val scheduledStopMs = call.argument<Number>("scheduledStopMs")?.toLong() ?: 0L
                    result.success(
                        chunkedDownloader.enqueue(
                            url,
                            title,
                            connections,
                            category,
                            startImmediately,
                            scheduledStartMs,
                            scheduledStopMs,
                        ),
                    )
                }
                "downloadEnqueueSystem" -> {
                    val url = call.argument<String>("url") ?: ""
                    val title = call.argument<String>("title") ?: ""
                    result.success(enqueueDownload(url, title))
                }
                "setDownloadStorage" -> {
                    val locationType = call.argument<String>("locationType") ?: "recommended"
                    val customPath = call.argument<String>("customPath") ?: ""
                    DownloadStorageHelper.saveStoragePreference(this, locationType, customPath)
                    result.success(true)
                }
                "setDownloadConcurrency" -> {
                    val unlimited = call.argument<Boolean>("unlimited") == true
                    chunkedDownloader.setUnlimitedConcurrency(unlimited)
                    result.success(true)
                }
                "openBatteryOptimizationSettings" -> {
                    val ok = runCatching {
                        startActivity(
                            Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                        )
                        true
                    }.getOrDefault(false)
                    result.success(ok)
                }
                "downloadRename" -> {
                    val id = call.argument<Number>("id")?.toLong() ?: -1L
                    val title = call.argument<String>("title") ?: ""
                    result.success(chunkedDownloader.renameTask(id, title))
                }
                "downloadSetCategory" -> {
                    val id = call.argument<Number>("id")?.toLong() ?: -1L
                    val category = call.argument<String>("category") ?: ""
                    result.success(chunkedDownloader.setCategory(id, category))
                }
                "downloadPauseAll" -> result.success(chunkedDownloader.pauseAll())
                "downloadResumeAll" -> inBackground(result) { chunkedDownloader.resumeAll() }
                "downloadDeleteWithFile" -> {
                    val id = call.argument<Number>("id")?.toLong() ?: -1L
                    inBackground(result) { chunkedDownloader.deleteWithFile(id) || cancelDownload(id) }
                }
                "downloadList" -> inBackground(result) {
                    val chunked = chunkedDownloader.list()
                    val legacy = listDownloads()
                    if (legacy.isEmpty()) chunked else chunked + legacy
                }
                "downloadPause" -> {
                    val id = call.argument<Number>("id")?.toLong() ?: -1L
                    result.success(chunkedDownloader.pause(id))
                }
                "downloadResume" -> {
                    val id = call.argument<Number>("id")?.toLong() ?: -1L
                    result.success(chunkedDownloader.resume(id))
                }
                "downloadCancel" -> {
                    val id = call.argument<Number>("id")?.toLong() ?: -1L
                    result.success(chunkedDownloader.cancel(id) || cancelDownload(id))
                }
                "downloadForget" -> {
                    val id = call.argument<Number>("id")?.toLong() ?: -1L
                    result.success(chunkedDownloader.forget(id) || forgetDownload(id))
                }
                "downloadOpen" -> {
                    val id = call.argument<Number>("id")?.toLong() ?: -1L
                    val chunkedItem = chunkedDownloader.list().firstOrNull { (it["id"] as? Long) == id }
                    val localUri = chunkedItem?.get("localUri") as? String
                    if (!localUri.isNullOrBlank()) {
                        val title = chunkedItem["title"] as? String ?: ""
                        val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(
                            title.substringAfterLast('.', "").lowercase(),
                        ) ?: "*/*"
                        val parsed = runCatching { Uri.parse(localUri) }.getOrNull()
                        val path = if (parsed?.scheme == "file") parsed.path.orEmpty() else ""
                        result.success(openFile(path, localUri, mime))
                    } else {
                        result.success(openDownload(id))
                    }
                }
                "tgState" -> result.success(telegramTd.getState())
                "tgStart" -> {
                    val apiId = call.argument<Number>("apiId")?.toInt() ?: 0
                    val apiHash = call.argument<String>("apiHash") ?: ""
                    inBackground(result) { telegramTd.start(apiId, apiHash) }
                }
                "tgSendPhone" -> {
                    val phone = call.argument<String>("phone") ?: ""
                    inBackground(result) { telegramTd.sendPhone(phone) }
                }
                "tgSendCode" -> {
                    val code = call.argument<String>("code") ?: ""
                    inBackground(result) { telegramTd.sendCode(code) }
                }
                "tgResendCode" -> inBackground(result) { telegramTd.resendCode() }
                "tgResetAuth" -> inBackground(result) { telegramTd.resetAuth() }
                "tgSetProxy" -> {
                    val type = call.argument<String>("type") ?: "socks5"
                    val server = call.argument<String>("server") ?: ""
                    val port = call.argument<Number>("port")?.toInt() ?: 0
                    val username = call.argument<String>("username") ?: ""
                    val password = call.argument<String>("password") ?: ""
                    val secret = call.argument<String>("secret") ?: ""
                    inBackground(result) {
                        telegramTd.setProxy(type, server, port, username, password, secret)
                    }
                }
                "tgSendPassword" -> {
                    val password = call.argument<String>("password") ?: ""
                    inBackground(result) { telegramTd.sendPassword(password) }
                }
                "tgLogout" -> inBackground(result) { telegramTd.logout() }
                "tgListFiles" -> {
                    val chatMode = call.argument<String>("chatMode") ?: "bot"
                    inBackground(result) { telegramTd.listSavedFiles(chatMode) }
                }
                "tgDownloadFile" -> {
                    val fileId = call.argument<Number>("fileId")?.toInt() ?: 0
                    val fileName = call.argument<String>("fileName") ?: ""
                    result.success(telegramTd.downloadFile(fileId, fileName))
                }
                "tgCancelDownload" -> {
                    val fileId = call.argument<Number>("fileId")?.toInt() ?: 0
                    result.success(telegramTd.cancelDownload(fileId))
                }
                "tgOpenFile" -> {
                    val localUri = call.argument<String>("localUri") ?: ""
                    val fileName = call.argument<String>("fileName") ?: ""
                    val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(
                        fileName.substringAfterLast('.', "").lowercase(),
                    ) ?: "*/*"
                    val parsed = runCatching { Uri.parse(localUri) }.getOrNull()
                    val path = if (parsed?.scheme == "file" || parsed?.scheme == null) parsed?.path ?: localUri else ""
                    result.success(openFile(path, localUri, mime))
                }
                "tgDeleteFile" -> {
                    val fileId = call.argument<Number>("fileId")?.toInt() ?: 0
                    val localUri = call.argument<String>("localUri") ?: ""
                    inBackground(result) { telegramTd.deleteDownloadedFile(fileId, localUri) }
                }
                "tgAddProxyLinks" -> {
                    val rawText = call.argument<String>("rawText") ?: ""
                    inBackground(result) { telegramTd.addProxyLinksBatch(rawText) }
                }
                "tgListProxies" -> result.success(telegramTd.listProxies())
                "tgTestProxies" -> inBackground(result) { telegramTd.testAndSelectBestProxy() }
                "tgActivateProxy" -> {
                    val id = call.argument<String>("id") ?: ""
                    inBackground(result) { telegramTd.activateProxyById(id) }
                }
                "tgRemoveProxy" -> {
                    val id = call.argument<String>("id") ?: ""
                    inBackground(result) { telegramTd.removeProxyById(id) }
                }
                "tgGetProxyChannel" -> result.success(telegramTd.getSavedProxyChannel())
                "tgFetchChannelProxies" -> {
                    val channel = call.argument<String>("channel") ?: ""
                    inBackground(result) { telegramTd.fetchProxiesFromChannel(channel) }
                }
                "findResidualFiles" -> {
                    val pkgs = call.argument<List<String>>("packages") ?: emptyList()
                    val labels = call.argument<List<String>>("labels") ?: emptyList()
                    inBackground(result) { findResidualFiles(pkgs, labels) }
                }
                "deleteResidualPaths" -> {
                    val paths = call.argument<List<String>>("paths") ?: emptyList()
                    inBackground(result) { deleteResidualPaths(paths) }
                }
                "openAllFilesAccess" -> result.success(openAllFilesAccess())
                "setDownloadSpeedLimit" -> {
                    val kbps = call.argument<Number>("kbps")?.toInt() ?: 0
                    chunkedDownloader.setSpeedLimitKbps(kbps)
                    result.success(true)
                }
                "getDownloadSpeedLimit" -> result.success(chunkedDownloader.getSpeedLimitKbps())
                "setDownloadWifiOnly" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    chunkedDownloader.setWifiOnly(enabled)
                    result.success(true)
                }
                "getDownloadWifiOnly" -> result.success(chunkedDownloader.isWifiOnly())
                "downloadReorder" -> {
                    val raw = call.argument<List<Number>>("orderedIds") ?: emptyList()
                    result.success(chunkedDownloader.reorderTasks(raw.map { it.toLong() }))
                }
                "downloadSetItemSchedule" -> {
                    maybeRequestNotificationPermission()
                    val id = call.argument<Number>("id")?.toLong() ?: -1L
                    val startMs = call.argument<Number>("startMs")?.toLong() ?: 0L
                    val stopMs = call.argument<Number>("stopMs")?.toLong() ?: 0L
                    DownloadScheduleManager.setHttpItemSchedule(applicationContext, id, startMs, stopMs)
                    result.success(true)
                }
                "downloadSetGlobalSchedule" -> {
                    maybeRequestNotificationPermission()
                    val startMs = call.argument<Number>("startMs")?.toLong() ?: 0L
                    val stopMs = call.argument<Number>("stopMs")?.toLong() ?: 0L
                    DownloadScheduleManager.setHttpGlobalSchedule(applicationContext, startMs, stopMs)
                    result.success(true)
                }
                "tgReorderFiles" -> {
                    val raw = call.argument<List<Number>>("orderedIds") ?: emptyList()
                    result.success(telegramTd.reorderFiles(raw.map { it.toInt() }))
                }
                "tgPauseAll" -> result.success(telegramTd.pauseAllTg())
                "tgSetItemSchedule" -> {
                    maybeRequestNotificationPermission()
                    val fileId = call.argument<Number>("fileId")?.toInt() ?: 0
                    val fileName = call.argument<String>("fileName") ?: ""
                    val startMs = call.argument<Number>("startMs")?.toLong() ?: 0L
                    val stopMs = call.argument<Number>("stopMs")?.toLong() ?: 0L
                    DownloadScheduleManager.setTgItemSchedule(applicationContext, fileId, fileName, startMs, stopMs)
                    result.success(true)
                }
                "tgSetGlobalSchedule" -> {
                    maybeRequestNotificationPermission()
                    val startMs = call.argument<Number>("startMs")?.toLong() ?: 0L
                    val stopMs = call.argument<Number>("stopMs")?.toLong() ?: 0L
                    val rawFiles = call.argument<List<Map<String, Any?>>>("files") ?: emptyList()
                    val pairs = rawFiles.mapNotNull { m ->
                        val fid = (m["fileId"] as? Number)?.toInt() ?: 0
                        if (fid > 0) fid to (m["name"]?.toString() ?: "") else null
                    }
                    DownloadScheduleManager.setTgGlobalSchedule(applicationContext, startMs, stopMs, pairs)
                    result.success(true)
                }
                "getSchedulesSnapshot" -> result.success(DownloadScheduleManager.getSnapshot(applicationContext))
                "openExactAlarmSettings" -> result.success(DownloadScheduleManager.openExactAlarmSettings(this))
                "openExternalUrl" -> {
                    val url = call.argument<String>("url") ?: ""
                    result.success(
                        runCatching {
                            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url))
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(intent)
                            true
                        }.getOrDefault(false),
                    )
                }
                "requestMediaPermissions" -> requestMediaPermissions(result)
                "hasMediaPermissions" -> result.success(hasMediaPermissions())
                "installedAppsDetailed" -> inBackground(result) { installedAppsDetailed() }
                "deviceInfo" -> inBackground(result) { deviceInfo() }
                "appIcon" -> {
                    val pkg = call.argument<String>("package") ?: ""
                    inBackground(result) { appIcon(pkg) }
                }
                "openAppSettings" -> {
                    val pkg = call.argument<String>("package") ?: ""
                    result.success(openAppSettings(pkg))
                }
                "uninstallApp" -> {
                    val pkg = call.argument<String>("package") ?: ""
                    uninstallApp(pkg, result)
                }
                "launchApp" -> {
                    val pkg = call.argument<String>("package") ?: ""
                    result.success(launchApp(pkg))
                }
                "boostMemory" -> {
                    val exclude = (call.argument<List<String>>("exclude") ?: emptyList()).toSet()
                    inBackground(result) { boostMemory(exclude) }
                }
                "openUsageAccessSettings" -> result.success(openUsageAccessSettings())
                "shareText" -> {
                    val text = call.argument<String>("text") ?: ""
                    val subject = call.argument<String>("subject") ?: ""
                    result.success(shareText(text, subject))
                }
                "openStore" -> {
                    val pkg = call.argument<String>("package") ?: ""
                    val store = call.argument<String>("store") ?: ""
                    val fallbackUrl = call.argument<String>("fallbackUrl") ?: ""
                    result.success(openStore(pkg, store, fallbackUrl))
                }
                "saveSecret" -> {
                    val key = call.argument<String>("key") ?: ""
                    val value = call.argument<String>("value") ?: ""
                    inBackground(result) { saveSecret(key, value) }
                }
                "readSecret" -> {
                    val key = call.argument<String>("key") ?: ""
                    inBackground(result) { readSecret(key) }
                }
                "scanStorageBreakdown" -> inBackground(result) { scanStorageBreakdown() }
                "getMediaFiles" -> {
                    val category = call.argument<String>("category") ?: "large"
                    val minBytes = (call.argument<Number>("minBytes"))?.toLong() ?: 0L
                    val limit = call.argument<Int>("limit") ?: 100
                    inBackground(result) { getMediaFiles(category, minBytes, limit) }
                }
                "deleteFiles" -> {
                    val paths = call.argument<List<String>>("paths") ?: emptyList()
                    val uris = call.argument<List<String>>("uris") ?: emptyList()
                    inBackground(result) { deleteFiles(paths, uris) }
                }
                "openFile" -> {
                    val path = call.argument<String>("path") ?: ""
                    val uri = call.argument<String>("uri") ?: ""
                    val mimeType = call.argument<String>("mimeType") ?: ""
                    result.success(openFile(path, uri, mimeType))
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun captureSharedText(intent: Intent?, notifyFlutter: Boolean = false) {
        if (intent?.action != Intent.ACTION_SEND) return
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.trim().orEmpty()
        if (text.isEmpty()) return
        pendingSharedText = text
        if (notifyFlutter) appHubChannel?.invokeMethod("sharedTextReceived", text)
    }

    private fun downloadManager(): DownloadManager? =
        getSystemService(Context.DOWNLOAD_SERVICE) as? DownloadManager

    private fun trackedDownloadIds(): MutableSet<Long> {
        val raw = getSharedPreferences(DOWNLOAD_PREFS, Context.MODE_PRIVATE)
            .getStringSet(DOWNLOAD_IDS_KEY, emptySet()) ?: emptySet()
        return raw.mapNotNull { it.toLongOrNull() }.toMutableSet()
    }

    private fun saveTrackedDownloadIds(ids: Set<Long>) {
        getSharedPreferences(DOWNLOAD_PREFS, Context.MODE_PRIVATE).edit()
            .putStringSet(DOWNLOAD_IDS_KEY, ids.map { it.toString() }.toSet())
            .apply()
    }

    private fun normalizeDownloadUri(rawUrl: String): Uri? {
        val parsed = runCatching { Uri.parse(rawUrl.trim()).normalizeScheme() }.getOrNull() ?: return null
        val host = parsed.host?.lowercase() ?: return parsed
        if (host != "github.com" && host != "www.github.com") return parsed

        // GitHub repository blob pages are HTML; convert the common public form
        // to raw.githubusercontent.com so DownloadManager receives file bytes.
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

    private fun safeDownloadFileName(uri: Uri, rawTitle: String): String {
        val guessed = URLUtil.guessFileName(uri.toString(), null, null)
        val pathName = uri.lastPathSegment.orEmpty().substringBefore('?')
        val proposedName = rawTitle.trim().ifBlank {
            if (pathName.isNotBlank() && pathName != "download") pathName else guessed
        }
        return proposedName.map { ch ->
            if (ch.isLetterOrDigit() || ch in " ._-()") ch else '_'
        }.joinToString("").trim().trim('.').ifBlank { "download" }
    }

    private fun enqueueDownload(rawUrl: String, rawTitle: String): Long? = runCatching {
        val uri = normalizeDownloadUri(rawUrl) ?: return null
        if (uri.scheme !in setOf("http", "https") || uri.host.isNullOrBlank() || !uri.userInfo.isNullOrBlank()) {
            return null
        }
        val manager = downloadManager() ?: return null
        val fileName = safeDownloadFileName(uri, rawTitle)
        val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(
            fileName.substringAfterLast('.', "").lowercase(),
        )
        val request = DownloadManager.Request(uri).apply {
            setTitle(fileName)
            setDescription(uri.host)
            addRequestHeader("User-Agent", "IceDragon App Hub/1.1 (Android)")
            addRequestHeader("Accept", "application/octet-stream, */*;q=0.8")
            if (!mime.isNullOrBlank()) setMimeType(mime)
            setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
            setAllowedNetworkTypes(DownloadManager.Request.NETWORK_WIFI or DownloadManager.Request.NETWORK_MOBILE)
            setAllowedOverRoaming(false)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, "IceDragonHub/$fileName")
            } else {
                // Avoid legacy broad storage permission on old Android versions.
                setDestinationInExternalFilesDir(this@MainActivity, Environment.DIRECTORY_DOWNLOADS, fileName)
            }
        }
        val id = manager.enqueue(request)
        trackedDownloadIds().apply { add(id) }.also(::saveTrackedDownloadIds)
        id
    }.getOrNull()

    private fun listDownloads(): List<Map<String, Any?>> {
        val manager = downloadManager() ?: return emptyList()
        val ids = trackedDownloadIds().toLongArray()
        if (ids.isEmpty()) return emptyList()
        val output = mutableListOf<Map<String, Any?>>()
        manager.query(DownloadManager.Query().setFilterById(*ids)).use { cursor ->
            val idCol = cursor.getColumnIndex(DownloadManager.COLUMN_ID)
            val uriCol = cursor.getColumnIndex(DownloadManager.COLUMN_URI)
            val titleCol = cursor.getColumnIndex(DownloadManager.COLUMN_TITLE)
            val statusCol = cursor.getColumnIndex(DownloadManager.COLUMN_STATUS)
            val reasonCol = cursor.getColumnIndex(DownloadManager.COLUMN_REASON)
            val totalCol = cursor.getColumnIndex(DownloadManager.COLUMN_TOTAL_SIZE_BYTES)
            val downloadedCol = cursor.getColumnIndex(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR)
            val localUriCol = cursor.getColumnIndex(DownloadManager.COLUMN_LOCAL_URI)
            while (cursor.moveToNext()) {
                val status = if (statusCol >= 0) cursor.getInt(statusCol) else DownloadManager.STATUS_FAILED
                val statusName = when (status) {
                    DownloadManager.STATUS_PENDING -> "pending"
                    DownloadManager.STATUS_RUNNING -> "running"
                    DownloadManager.STATUS_PAUSED -> "paused"
                    DownloadManager.STATUS_SUCCESSFUL -> "completed"
                    else -> "failed"
                }
                val itemUrl = if (uriCol >= 0) cursor.getString(uriCol).orEmpty() else ""
                val itemTitle = if (titleCol >= 0) cursor.getString(titleCol).orEmpty() else ""
                output.add(mapOf(
                    "id" to if (idCol >= 0) cursor.getLong(idCol) else -1L,
                    "url" to itemUrl,
                    "title" to itemTitle,
                    "status" to statusName,
                    "category" to DownloadStorageHelper.autoCategory(itemTitle, "", itemUrl),
                    "reason" to if (reasonCol >= 0) cursor.getInt(reasonCol) else 0,
                    "reasonText" to downloadReasonText(
                        status,
                        if (reasonCol >= 0) cursor.getInt(reasonCol) else 0,
                    ),
                    "totalBytes" to if (totalCol >= 0) cursor.getLong(totalCol) else -1L,
                    "downloadedBytes" to if (downloadedCol >= 0) cursor.getLong(downloadedCol) else 0L,
                    "localUri" to if (localUriCol >= 0) cursor.getString(localUriCol).orEmpty() else "",
                ))
            }
        }
        return output.sortedByDescending { it["id"] as? Long ?: 0L }
    }

    private fun downloadReasonText(status: Int, reason: Int): String = when (status) {
        DownloadManager.STATUS_PAUSED -> when (reason) {
            DownloadManager.PAUSED_WAITING_TO_RETRY -> "Waiting to retry"
            DownloadManager.PAUSED_WAITING_FOR_NETWORK -> "Waiting for network"
            DownloadManager.PAUSED_QUEUED_FOR_WIFI -> "Waiting for Wi-Fi"
            else -> "Paused by Android"
        }
        DownloadManager.STATUS_FAILED -> when (reason) {
            DownloadManager.ERROR_FILE_ERROR -> "Storage or file error"
            DownloadManager.ERROR_UNHANDLED_HTTP_CODE -> "Server returned an unsupported HTTP status"
            DownloadManager.ERROR_HTTP_DATA_ERROR -> "Network data error"
            DownloadManager.ERROR_TOO_MANY_REDIRECTS -> "Too many redirects"
            DownloadManager.ERROR_INSUFFICIENT_SPACE -> "Not enough storage space"
            DownloadManager.ERROR_DEVICE_NOT_FOUND -> "Storage device unavailable"
            DownloadManager.ERROR_CANNOT_RESUME -> "Download cannot resume"
            DownloadManager.ERROR_FILE_ALREADY_EXISTS -> "File already exists"
            else -> "Download failed"
        }
        else -> ""
    }

    private fun cancelDownload(id: Long): Boolean = runCatching {
        if (id <= 0L) return false
        val removed = (downloadManager()?.remove(id) ?: 0) > 0
        forgetDownload(id)
        removed
    }.getOrDefault(false)

    private fun forgetDownload(id: Long): Boolean {
        if (id <= 0L) return false
        val ids = trackedDownloadIds()
        val removed = ids.remove(id)
        if (removed) saveTrackedDownloadIds(ids)
        return removed
    }

    private fun openDownload(id: Long): Boolean = runCatching {
        val manager = downloadManager() ?: return false
        val uri = manager.getUriForDownloadedFile(id) ?: return false
        val mime = manager.getMimeTypeForDownloadedFile(id) ?: "*/*"
        val path = if (uri.scheme == "file") uri.path.orEmpty() else ""
        openFile(path, uri.toString(), mime)
    }.getOrDefault(false)

    private fun inBackground(result: Result, work: () -> Any?) {
        worker.execute {
            val value = try {
                work()
            } catch (_: Throwable) {
                null
            }
            main.post { result.success(value) }
        }
    }

    private fun isTv(config: Configuration) =
        config.uiMode and Configuration.UI_MODE_TYPE_MASK == Configuration.UI_MODE_TYPE_TELEVISION

    private fun appIcon(pkg: String): ByteArray? = runCatching {
        val drawable = packageManager.getApplicationIcon(pkg)
        val size = 96
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        drawable.setBounds(0, 0, size, size)
        drawable.draw(Canvas(bitmap))
        ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
    }.getOrNull()

    private fun hasUsageAccess(): Boolean {
        val appOps = getSystemService(AppOpsManager::class.java) ?: return false
        val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            appOps.unsafeCheckOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), packageName)
        } else {
            @Suppress("DEPRECATION")
            appOps.checkOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), packageName)
        }
        return mode == AppOpsManager.MODE_ALLOWED
    }

    private fun deviceInfo(): Map<String, Any> {
        val am = getSystemService(ActivityManager::class.java)
        val memInfo = ActivityManager.MemoryInfo()
        am?.getMemoryInfo(memInfo)
        val stat = StatFs(Environment.getDataDirectory().path)
        return mapOf(
            "sdkInt" to Build.VERSION.SDK_INT,
            "release" to (Build.VERSION.RELEASE ?: ""),
            "manufacturer" to (Build.MANUFACTURER ?: ""),
            "model" to (Build.MODEL ?: ""),
            "abi" to (Build.SUPPORTED_ABIS.firstOrNull() ?: ""),
            "totalRamBytes" to memInfo.totalMem,
            "availRamBytes" to memInfo.availMem,
            "totalStorageBytes" to stat.totalBytes,
            "freeStorageBytes" to stat.availableBytes,
            "hasUsageAccess" to hasUsageAccess(),
        )
    }

    private fun installedAppsDetailed(): List<Map<String, Any>> {
        val pm = packageManager
        val withIcon = listOf(Intent.CATEGORY_LAUNCHER, Intent.CATEGORY_LEANBACK_LAUNCHER)
            .flatMap { pm.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(it), 0) }
            .map { it.activityInfo.packageName }
            .toSet()
        val packages = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.getInstalledPackages(PackageManager.PackageInfoFlags.of(PackageManager.GET_PERMISSIONS.toLong()))
        } else {
            @Suppress("DEPRECATION")
            pm.getInstalledPackages(PackageManager.GET_PERMISSIONS)
        }
        val usageOk = hasUsageAccess()
        val storageStats = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && usageOk) {
            getSystemService(StorageStatsManager::class.java)
        } else {
            null
        }
        val user = Process.myUserHandle()
        val result = ArrayList<Map<String, Any>>(packages.size)
        for (pkgInfo in packages) {
            val appInfo = pkgInfo.applicationInfo ?: continue
            if (appInfo.packageName == packageName) continue
            if ((appInfo.flags and ApplicationInfo.FLAG_HAS_CODE) == 0) continue

            val isSystem = (appInfo.flags and ApplicationInfo.FLAG_SYSTEM) != 0 &&
                (appInfo.flags and ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) == 0
            val verCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                pkgInfo.longVersionCode
            } else {
                @Suppress("DEPRECATION")
                pkgInfo.versionCode.toLong()
            }
            val category = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) appInfo.category else -1
            @Suppress("DEPRECATION")
            val isGame = (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) category == ApplicationInfo.CATEGORY_GAME else false) ||
                ((appInfo.flags and ApplicationInfo.FLAG_IS_GAME) != 0)
            val minSdk = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) appInfo.minSdkVersion else 24
            val installer = runCatching {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    pm.getInstallSourceInfo(pkgInfo.packageName).installingPackageName ?: ""
                } else {
                    @Suppress("DEPRECATION")
                    pm.getInstallerPackageName(pkgInfo.packageName) ?: ""
                }
            }.getOrDefault("")

            var apkBytes = 0L
            appInfo.sourceDir?.let { path ->
                val f = File(path)
                if (f.exists()) apkBytes += f.length()
            }
            appInfo.splitSourceDirs?.forEach { path ->
                val f = File(path)
                if (f.exists()) apkBytes += f.length()
            }

            var dataBytes = 0L
            var cacheBytes = 0L
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && storageStats != null) {
                runCatching {
                    val uuid = runCatching { appInfo.storageUuid }.getOrNull() ?: StorageManager.UUID_DEFAULT
                    val stats = storageStats.queryStatsForPackage(uuid, pkgInfo.packageName, user)
                    if (stats.appBytes > apkBytes) apkBytes = stats.appBytes
                    dataBytes = stats.dataBytes
                    cacheBytes = stats.cacheBytes
                }
            }

            val reqPerms = pkgInfo.requestedPermissions?.filterNotNull() ?: emptyList()
            val permFlags = pkgInfo.requestedPermissionsFlags
            val grantedPerms = ArrayList<String>()
            if (permFlags != null) {
                for (i in reqPerms.indices) {
                    if (i < permFlags.size && (permFlags[i] and PackageInfo.REQUESTED_PERMISSION_GRANTED) != 0) {
                        grantedPerms.add(reqPerms[i])
                    }
                }
            }

            result.add(
                mapOf(
                    "package" to pkgInfo.packageName,
                    "label" to appInfo.loadLabel(pm).toString(),
                    "launcher" to (pkgInfo.packageName in withIcon),
                    "system" to isSystem,
                    "versionName" to (pkgInfo.versionName ?: ""),
                    "versionCode" to verCode,
                    "firstInstallTime" to pkgInfo.firstInstallTime,
                    "lastUpdateTime" to pkgInfo.lastUpdateTime,
                    "category" to category,
                    "isGame" to isGame,
                    "minSdk" to minSdk,
                    "targetSdk" to appInfo.targetSdkVersion,
                    "installer" to installer,
                    "apkBytes" to apkBytes,
                    "dataBytes" to dataBytes,
                    "cacheBytes" to cacheBytes,
                    "permissions" to reqPerms,
                    "grantedPermissions" to grantedPerms,
                ),
            )
        }
        return result
    }

    private fun openAppSettings(pkg: String): Boolean = runCatching {
        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
            data = Uri.parse("package:$pkg")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        startActivity(intent)
        true
    }.getOrDefault(false)

    private fun isPackageInstalled(pkg: String): Boolean = runCatching {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            packageManager.getPackageInfo(pkg, PackageManager.PackageInfoFlags.of(0))
        } else {
            @Suppress("DEPRECATION")
            packageManager.getPackageInfo(pkg, 0)
        }
        true
    }.getOrDefault(false)

    private fun uninstallApp(pkg: String, result: Result) {
        if (pkg.isBlank() || pkg == packageName || !isPackageInstalled(pkg)) {
            result.success(false)
            return
        }
        pendingUninstall?.second?.success(false)
        pendingUninstall = pkg to result
        val intent = Intent(Intent.ACTION_DELETE).apply {
            data = Uri.parse("package:$pkg")
            putExtra(Intent.EXTRA_RETURN_RESULT, true)
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, UNINSTALL_REQUEST)
        } catch (_: Exception) {
            pendingUninstall = null
            result.success(false)
        }
    }

    private fun launchApp(pkg: String): Boolean = runCatching {
        val pm = packageManager
        val intent = pm.getLaunchIntentForPackage(pkg)
            ?: if (isTv(resources.configuration)) pm.getLeanbackLaunchIntentForPackage(pkg) else null
        if (intent == null) return@runCatching false
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivity(intent)
        true
    }.getOrDefault(false)

    private fun boostMemory(exclude: Set<String>): Map<String, Any> {
        val am = getSystemService(ActivityManager::class.java) ?: return emptyMap()
        val beforeInfo = ActivityManager.MemoryInfo()
        am.getMemoryInfo(beforeInfo)
        val beforeRunning = runCatching {
            am.runningAppProcesses
                ?.mapNotNull { it.processName?.substringBefore(':') }
                ?.toSet()
        }.getOrNull() ?: emptySet()
        val pm = packageManager
        @Suppress("DEPRECATION")
        val apps = pm.getInstalledApplications(0)
        // Android 14+ limits third-party apps to killing only their own processes.
        if (Build.VERSION.SDK_INT < 34) {
            for (app in apps) {
                val pkg = app.packageName
                if (pkg == packageName || pkg in exclude) continue
                if ((app.flags and ApplicationInfo.FLAG_SYSTEM) != 0) continue
                if ((app.flags and ApplicationInfo.FLAG_PERSISTENT) != 0) continue
                runCatching { am.killBackgroundProcesses(pkg) }
            }
        }
        val cutoff = System.currentTimeMillis() - 600_000L
        var cleanedCaches = 0
        listOfNotNull(cacheDir, externalCacheDir).forEach { dir ->
            dir.listFiles()?.forEach { child ->
                if (child.isFile && child.lastModified() < cutoff && child.delete()) {
                    cleanedCaches++
                }
            }
        }
        System.gc()
        val afterRunning = runCatching {
            am.runningAppProcesses
                ?.mapNotNull { it.processName?.substringBefore(':') }
                ?.toSet()
        }.getOrNull() ?: emptySet()
        val confirmedStopped = beforeRunning.count { pkg ->
            pkg != packageName && pkg !in exclude && pkg !in afterRunning
        } + cleanedCaches
        val afterInfo = ActivityManager.MemoryInfo()
        am.getMemoryInfo(afterInfo)
        return mapOf(
            "beforeAvailBytes" to beforeInfo.availMem,
            "afterAvailBytes" to afterInfo.availMem,
            "totalBytes" to afterInfo.totalMem,
            "touchedCount" to confirmedStopped,
        )
    }

    private fun maybeRequestNotificationPermission() {
        if (Build.VERSION.SDK_INT >= 33) {
            val granted = androidx.core.content.ContextCompat.checkSelfPermission(
                this,
                "android.permission.POST_NOTIFICATIONS",
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) {
                runCatching {
                    requestPermissions(arrayOf("android.permission.POST_NOTIFICATIONS"), 901)
                }
            }
        }
    }

    private fun openUsageAccessSettings(): Boolean = runCatching {
        startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        true
    }.getOrDefault(false)

    private fun shareText(text: String, subject: String): Boolean = runCatching {
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, text)
            if (subject.isNotBlank()) putExtra(Intent.EXTRA_SUBJECT, subject)
        }
        startActivity(Intent.createChooser(send, subject.ifBlank { getString(R.string.app_name) }))
        true
    }.getOrDefault(false)

    private fun openStore(pkg: String, store: String, fallbackUrl: String): Boolean {
        val validPkg = Regex("^[a-zA-Z][a-zA-Z0-9_]*(\\.[a-zA-Z0-9_]+)+$").matches(pkg)
        val deepUri = if (validPkg) {
            when (store) {
                "bazaar" -> "bazaar://details?id=$pkg"
                "myket" -> "myket://details?id=$pkg"
                "googlePlay" -> "market://details?id=$pkg"
                else -> ""
            }
        } else {
            ""
        }
        if (deepUri.isNotEmpty()) {
            val launched = runCatching {
                val intent = Intent(Intent.ACTION_VIEW, Uri.parse(deepUri)).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(intent)
                true
            }.getOrDefault(false)
            if (launched) return true
        }
        val parsedFallback = runCatching { Uri.parse(fallbackUrl.trim()) }.getOrNull()
        if (parsedFallback != null &&
            parsedFallback.scheme.equals("https", ignoreCase = true) &&
            !parsedFallback.host.isNullOrBlank()
        ) {
            return runCatching {
                startActivity(
                    Intent(Intent.ACTION_VIEW, parsedFallback).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    },
                )
                true
            }.getOrDefault(false)
        }
        return false
    }

    private fun getOrCreateAesKey(): SecretKey {
        val ks = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
        val existing = ks.getEntry(HUB_KEY_ALIAS, null) as? KeyStore.SecretKeyEntry
        if (existing != null) return existing.secretKey
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE_PROVIDER)
        generator.init(
            KeyGenParameterSpec.Builder(
                HUB_KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return generator.generateKey()
    }

    private fun saveSecret(key: String, value: String): Boolean {
        if (key.isBlank()) return false
        val prefs = getSharedPreferences(HUB_SECURE_PREFS, Context.MODE_PRIVATE)
        if (value.isBlank()) {
            prefs.edit().remove(key).apply()
            return true
        }
        return runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, getOrCreateAesKey())
            val iv = cipher.iv
            val encrypted = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
            val combined = ByteArray(iv.size + encrypted.size)
            System.arraycopy(iv, 0, combined, 0, iv.size)
            System.arraycopy(encrypted, 0, combined, iv.size, encrypted.size)
            prefs.edit().putString(key, Base64.encodeToString(combined, Base64.NO_WRAP)).apply()
            true
        }.getOrDefault(false)
    }

    private fun readSecret(key: String): String {
        if (key.isBlank()) return ""
        val prefs = getSharedPreferences(HUB_SECURE_PREFS, Context.MODE_PRIVATE)
        val encoded = prefs.getString(key, null) ?: return ""
        return runCatching {
            val combined = Base64.decode(encoded, Base64.NO_WRAP)
            if (combined.size <= GCM_IV_LEN) return ""
            val iv = combined.copyOfRange(0, GCM_IV_LEN)
            val ciphertext = combined.copyOfRange(GCM_IV_LEN, combined.size)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, getOrCreateAesKey(), GCMParameterSpec(128, iv))
            String(cipher.doFinal(ciphertext), Charsets.UTF_8)
        }.getOrElse {
            prefs.edit().remove(key).apply()
            ""
        }
    }

    private fun hasMediaPermissions(): Boolean {
        if (Build.VERSION.SDK_INT >= 34) {
            val visualSelected = androidx.core.content.ContextCompat.checkSelfPermission(
                this,
                "android.permission.READ_MEDIA_VISUAL_USER_SELECTED",
            ) == PackageManager.PERMISSION_GRANTED
            val hasMedia = listOf(
                android.Manifest.permission.READ_MEDIA_IMAGES,
                android.Manifest.permission.READ_MEDIA_VIDEO,
                android.Manifest.permission.READ_MEDIA_AUDIO,
            ).any {
                androidx.core.content.ContextCompat.checkSelfPermission(this, it) ==
                    PackageManager.PERMISSION_GRANTED
            }
            return hasMedia || visualSelected
        }
        val perms = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            arrayOf(
                android.Manifest.permission.READ_MEDIA_IMAGES,
                android.Manifest.permission.READ_MEDIA_VIDEO,
                android.Manifest.permission.READ_MEDIA_AUDIO,
            )
        } else {
            arrayOf(android.Manifest.permission.READ_EXTERNAL_STORAGE)
        }
        return perms.all {
            androidx.core.content.ContextCompat.checkSelfPermission(this, it) ==
                PackageManager.PERMISSION_GRANTED
        }
    }

    private fun requestMediaPermissions(result: Result) {
        val perms = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            arrayOf(
                android.Manifest.permission.READ_MEDIA_IMAGES,
                android.Manifest.permission.READ_MEDIA_VIDEO,
                android.Manifest.permission.READ_MEDIA_AUDIO,
            )
        } else {
            arrayOf(android.Manifest.permission.READ_EXTERNAL_STORAGE)
        }
        val missing = perms.filter {
            androidx.core.content.ContextCompat.checkSelfPermission(this, it) !=
                PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) {
            result.success(true)
            return
        }
        pendingMediaPermResult?.success(hasMediaPermissions())
        pendingMediaPermResult = result
        androidx.core.app.ActivityCompat.requestPermissions(this, missing.toTypedArray(), MEDIA_PERM_REQUEST)
    }

    private fun scanStorageBreakdown(): Map<String, Any> {
        val stat = StatFs(Environment.getDataDirectory().path)
        val totalBytes = stat.totalBytes
        val freeBytes = stat.availableBytes

        var imagesBytes = 0L
        var imagesCount = 0
        var videosBytes = 0L
        var videosCount = 0
        var audioBytes = 0L
        var audioCount = 0
        var docsBytes = 0L
        var docsCount = 0

        // Images
        runCatching {
            val proj = arrayOf(MediaStore.Images.Media.SIZE)
            contentResolver.query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, proj, null, null, null)?.use { cursor ->
                val sizeCol = cursor.getColumnIndex(MediaStore.Images.Media.SIZE)
                while (cursor.moveToNext()) {
                    val s = if (sizeCol != -1) cursor.getLong(sizeCol) else 0L
                    if (s > 0) {
                        imagesBytes += s
                        imagesCount++
                    }
                }
            }
        }

        // Videos
        runCatching {
            val proj = arrayOf(MediaStore.Video.Media.SIZE)
            contentResolver.query(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, proj, null, null, null)?.use { cursor ->
                val sizeCol = cursor.getColumnIndex(MediaStore.Video.Media.SIZE)
                while (cursor.moveToNext()) {
                    val s = if (sizeCol != -1) cursor.getLong(sizeCol) else 0L
                    if (s > 0) {
                        videosBytes += s
                        videosCount++
                    }
                }
            }
        }

        // Audio
        runCatching {
            val proj = arrayOf(MediaStore.Audio.Media.SIZE)
            contentResolver.query(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, proj, null, null, null)?.use { cursor ->
                val sizeCol = cursor.getColumnIndex(MediaStore.Audio.Media.SIZE)
                while (cursor.moveToNext()) {
                    val s = if (sizeCol != -1) cursor.getLong(sizeCol) else 0L
                    if (s > 0) {
                        audioBytes += s
                        audioCount++
                    }
                }
            }
        }

        // Documents & Archives via MediaStore.Files + MediaStore.Downloads + Downloads/Documents walk
        runCatching {
            val docExtensions = setOf("pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "zip", "rar", "7z", "apk", "tar", "gz", "csv", "epub", "json")
            val seenKeys = HashSet<String>()
            val filesUri = MediaStore.Files.getContentUri("external")
            val proj = arrayOf(
                MediaStore.Files.FileColumns.DISPLAY_NAME,
                MediaStore.Files.FileColumns.SIZE,
                MediaStore.Files.FileColumns.MIME_TYPE,
            )
            contentResolver.query(filesUri, proj, null, null, null)?.use { cursor ->
                val nameCol = cursor.getColumnIndex(MediaStore.Files.FileColumns.DISPLAY_NAME)
                val sizeCol = cursor.getColumnIndex(MediaStore.Files.FileColumns.SIZE)
                val mimeCol = cursor.getColumnIndex(MediaStore.Files.FileColumns.MIME_TYPE)
                while (cursor.moveToNext()) {
                    val name = if (nameCol != -1) cursor.getString(nameCol).orEmpty() else ""
                    val mime = if (mimeCol != -1) cursor.getString(mimeCol).orEmpty() else ""
                    val ext = name.substringAfterLast('.', "").lowercase()
                    val isDoc = ext in docExtensions ||
                        mime == "application/pdf" ||
                        mime.startsWith("application/vnd.") ||
                        mime == "application/zip"
                    if (isDoc) {
                        val s = if (sizeCol != -1) cursor.getLong(sizeCol) else 0L
                        if (s > 0 && seenKeys.add("$name|$s")) {
                            docsBytes += s
                            docsCount++
                        }
                    }
                }
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val dlProj = arrayOf(
                    MediaStore.Downloads.DISPLAY_NAME,
                    MediaStore.Downloads.SIZE,
                )
                contentResolver.query(MediaStore.Downloads.EXTERNAL_CONTENT_URI, dlProj, null, null, null)?.use { cursor ->
                    val nameCol = cursor.getColumnIndex(MediaStore.Downloads.DISPLAY_NAME)
                    val sizeCol = cursor.getColumnIndex(MediaStore.Downloads.SIZE)
                    while (cursor.moveToNext()) {
                        val name = if (nameCol != -1) cursor.getString(nameCol).orEmpty() else ""
                        val s = if (sizeCol != -1) cursor.getLong(sizeCol) else 0L
                        val ext = name.substringAfterLast('.', "").lowercase()
                        if (s > 0 && ext in docExtensions && seenKeys.add("$name|$s")) {
                            docsBytes += s
                            docsCount++
                        }
                    }
                }
            }
            for (dirType in listOf(Environment.DIRECTORY_DOWNLOADS, Environment.DIRECTORY_DOCUMENTS)) {
                val dir = Environment.getExternalStoragePublicDirectory(dirType)
                if (dir != null && dir.exists()) {
                    dir.walkTopDown().maxDepth(4).forEach { f ->
                        if (f.isFile && f.extension.lowercase() in docExtensions) {
                            val s = f.length()
                            if (s > 0 && seenKeys.add("${f.name}|$s")) {
                                docsBytes += s
                                docsCount++
                            }
                        }
                    }
                }
            }
        }

        // Total apps size (APK + data + cache)
        var appsBytes = 0L
        runCatching {
            for (app in installedAppsDetailed()) {
                val b = (app["apkBytes"] as? Long) ?: 0L
                val d = (app["dataBytes"] as? Long) ?: 0L
                val c = (app["cacheBytes"] as? Long) ?: 0L
                appsBytes += (b + d + c)
            }
        }

        val accounted = freeBytes + imagesBytes + videosBytes + audioBytes + docsBytes + appsBytes
        val otherBytes = maxOf(0L, totalBytes - accounted)

        return mapOf(
            "totalBytes" to totalBytes,
            "freeBytes" to freeBytes,
            "imagesBytes" to imagesBytes,
            "imagesCount" to imagesCount,
            "videosBytes" to videosBytes,
            "videosCount" to videosCount,
            "audioBytes" to audioBytes,
            "audioCount" to audioCount,
            "documentsBytes" to docsBytes,
            "documentsCount" to docsCount,
            "appsBytes" to appsBytes,
            "otherBytes" to otherBytes,
            "hasMediaPermission" to hasMediaPermissions(),
        )
    }

    private fun getMediaFiles(category: String, minBytes: Long, limit: Int): List<Map<String, Any>> {
        val list = ArrayList<Map<String, Any>>()
        val maxItems = if (limit <= 0) 100 else limit

        when (category) {
            "images" -> {
                val proj = arrayOf(
                    MediaStore.Images.Media._ID,
                    MediaStore.Images.Media.DISPLAY_NAME,
                    MediaStore.Images.Media.DATA,
                    MediaStore.Images.Media.SIZE,
                    MediaStore.Images.Media.DATE_MODIFIED,
                    MediaStore.Images.Media.MIME_TYPE,
                )
                val sel = if (minBytes > 0) "${MediaStore.Images.Media.SIZE} >= ?" else null
                val args = if (minBytes > 0) arrayOf(minBytes.toString()) else null
                val sort = "${MediaStore.Images.Media.DATE_MODIFIED} DESC"
                runCatching {
                    contentResolver.query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, proj, sel, args, sort)?.use { cursor ->
                        val idCol = cursor.getColumnIndex(MediaStore.Images.Media._ID)
                        val nameCol = cursor.getColumnIndex(MediaStore.Images.Media.DISPLAY_NAME)
                        val pathCol = cursor.getColumnIndex(MediaStore.Images.Media.DATA)
                        val sizeCol = cursor.getColumnIndex(MediaStore.Images.Media.SIZE)
                        val dateCol = cursor.getColumnIndex(MediaStore.Images.Media.DATE_MODIFIED)
                        val mimeCol = cursor.getColumnIndex(MediaStore.Images.Media.MIME_TYPE)
                        while (cursor.moveToNext() && list.size < maxItems) {
                            val id = if (idCol != -1) cursor.getLong(idCol) else 0L
                            val name = if (nameCol != -1) cursor.getString(nameCol) ?: "" else ""
                            val path = if (pathCol != -1) cursor.getString(pathCol) ?: "" else ""
                            val size = if (sizeCol != -1) cursor.getLong(sizeCol) else 0L
                            val date = if (dateCol != -1) cursor.getLong(dateCol) * 1000L else 0L
                            val mime = if (mimeCol != -1) cursor.getString(mimeCol) ?: "image/jpeg" else "image/jpeg"
                            val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id).toString()
                            list.add(
                                mapOf(
                                    "id" to id.toString(),
                                    "name" to (name.ifEmpty { File(path).name }),
                                    "path" to path,
                                    "uri" to uri,
                                    "sizeBytes" to size,
                                    "dateModified" to date,
                                    "mimeType" to mime,
                                    "durationMs" to 0L,
                                )
                            )
                        }
                    }
                }
            }
            "videos" -> {
                val proj = arrayOf(
                    MediaStore.Video.Media._ID,
                    MediaStore.Video.Media.DISPLAY_NAME,
                    MediaStore.Video.Media.DATA,
                    MediaStore.Video.Media.SIZE,
                    MediaStore.Video.Media.DATE_MODIFIED,
                    MediaStore.Video.Media.MIME_TYPE,
                    MediaStore.Video.Media.DURATION,
                )
                val sel = if (minBytes > 0) "${MediaStore.Video.Media.SIZE} >= ?" else null
                val args = if (minBytes > 0) arrayOf(minBytes.toString()) else null
                val sort = "${MediaStore.Video.Media.DATE_MODIFIED} DESC"
                runCatching {
                    contentResolver.query(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, proj, sel, args, sort)?.use { cursor ->
                        val idCol = cursor.getColumnIndex(MediaStore.Video.Media._ID)
                        val nameCol = cursor.getColumnIndex(MediaStore.Video.Media.DISPLAY_NAME)
                        val pathCol = cursor.getColumnIndex(MediaStore.Video.Media.DATA)
                        val sizeCol = cursor.getColumnIndex(MediaStore.Video.Media.SIZE)
                        val dateCol = cursor.getColumnIndex(MediaStore.Video.Media.DATE_MODIFIED)
                        val mimeCol = cursor.getColumnIndex(MediaStore.Video.Media.MIME_TYPE)
                        val durCol = cursor.getColumnIndex(MediaStore.Video.Media.DURATION)
                        while (cursor.moveToNext() && list.size < maxItems) {
                            val id = if (idCol != -1) cursor.getLong(idCol) else 0L
                            val name = if (nameCol != -1) cursor.getString(nameCol) ?: "" else ""
                            val path = if (pathCol != -1) cursor.getString(pathCol) ?: "" else ""
                            val size = if (sizeCol != -1) cursor.getLong(sizeCol) else 0L
                            val date = if (dateCol != -1) cursor.getLong(dateCol) * 1000L else 0L
                            val mime = if (mimeCol != -1) cursor.getString(mimeCol) ?: "video/mp4" else "video/mp4"
                            val dur = if (durCol != -1) cursor.getLong(durCol) else 0L
                            val uri = ContentUris.withAppendedId(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, id).toString()
                            list.add(
                                mapOf(
                                    "id" to id.toString(),
                                    "name" to (name.ifEmpty { File(path).name }),
                                    "path" to path,
                                    "uri" to uri,
                                    "sizeBytes" to size,
                                    "dateModified" to date,
                                    "mimeType" to mime,
                                    "durationMs" to dur,
                                )
                            )
                        }
                    }
                }
            }
            "audio" -> {
                val proj = arrayOf(
                    MediaStore.Audio.Media._ID,
                    MediaStore.Audio.Media.DISPLAY_NAME,
                    MediaStore.Audio.Media.DATA,
                    MediaStore.Audio.Media.SIZE,
                    MediaStore.Audio.Media.DATE_MODIFIED,
                    MediaStore.Audio.Media.MIME_TYPE,
                    MediaStore.Audio.Media.DURATION,
                )
                val sel = if (minBytes > 0) "${MediaStore.Audio.Media.SIZE} >= ?" else null
                val args = if (minBytes > 0) arrayOf(minBytes.toString()) else null
                val sort = "${MediaStore.Audio.Media.DATE_MODIFIED} DESC"
                runCatching {
                    contentResolver.query(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, proj, sel, args, sort)?.use { cursor ->
                        val idCol = cursor.getColumnIndex(MediaStore.Audio.Media._ID)
                        val nameCol = cursor.getColumnIndex(MediaStore.Audio.Media.DISPLAY_NAME)
                        val pathCol = cursor.getColumnIndex(MediaStore.Audio.Media.DATA)
                        val sizeCol = cursor.getColumnIndex(MediaStore.Audio.Media.SIZE)
                        val dateCol = cursor.getColumnIndex(MediaStore.Audio.Media.DATE_MODIFIED)
                        val mimeCol = cursor.getColumnIndex(MediaStore.Audio.Media.MIME_TYPE)
                        val durCol = cursor.getColumnIndex(MediaStore.Audio.Media.DURATION)
                        while (cursor.moveToNext() && list.size < maxItems) {
                            val id = if (idCol != -1) cursor.getLong(idCol) else 0L
                            val name = if (nameCol != -1) cursor.getString(nameCol) ?: "" else ""
                            val path = if (pathCol != -1) cursor.getString(pathCol) ?: "" else ""
                            val size = if (sizeCol != -1) cursor.getLong(sizeCol) else 0L
                            val date = if (dateCol != -1) cursor.getLong(dateCol) * 1000L else 0L
                            val mime = if (mimeCol != -1) cursor.getString(mimeCol) ?: "audio/mpeg" else "audio/mpeg"
                            val dur = if (durCol != -1) cursor.getLong(durCol) else 0L
                            val uri = ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, id).toString()
                            list.add(
                                mapOf(
                                    "id" to id.toString(),
                                    "name" to (name.ifEmpty { File(path).name }),
                                    "path" to path,
                                    "uri" to uri,
                                    "sizeBytes" to size,
                                    "dateModified" to date,
                                    "mimeType" to mime,
                                    "durationMs" to dur,
                                )
                            )
                        }
                    }
                }
            }
            "documents" -> {
                val docExtensions = setOf("pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "zip", "rar", "7z", "apk", "tar", "gz")
                val downloadsDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                if (downloadsDir != null && downloadsDir.exists()) {
                    downloadsDir.walkTopDown().maxDepth(3).forEach { f ->
                        if (f.isFile && f.extension.lowercase() in docExtensions && list.size < maxItems) {
                            val size = f.length()
                            if (minBytes <= 0 || size >= minBytes) {
                                val ext = f.extension.lowercase()
                                val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "application/octet-stream"
                                list.add(
                                    mapOf(
                                        "id" to f.absolutePath.hashCode().toString(),
                                        "name" to f.name,
                                        "path" to f.absolutePath,
                                        "uri" to Uri.fromFile(f).toString(),
                                        "sizeBytes" to size,
                                        "dateModified" to f.lastModified(),
                                        "mimeType" to mime,
                                        "durationMs" to 0L,
                                    )
                                )
                            }
                        }
                    }
                }
            }
            "large" -> {
                val threshold = if (minBytes > 0) minBytes else (20L * 1024L * 1024L) // 20 MB default
                val combined = ArrayList<Map<String, Any>>()
                combined.addAll(getMediaFiles("videos", threshold, maxItems))
                combined.addAll(getMediaFiles("images", threshold, maxItems))
                combined.addAll(getMediaFiles("documents", threshold, maxItems))
                combined.sortByDescending { (it["sizeBytes"] as? Long) ?: 0L }
                return combined.take(maxItems)
            }
        }
        return list
    }

    private fun deleteFiles(paths: List<String>, uris: List<String>): Map<String, Any> {
        var count = 0
        var bytesFreed = 0L

        for (path in paths) {
            if (path.isNotBlank()) {
                val f = File(path)
                if (f.exists()) {
                    val len = f.length()
                    if (f.delete()) {
                        count++
                        bytesFreed += len
                    }
                }
            }
        }

        for (u in uris) {
            if (u.isNotBlank() && u.startsWith("content://")) {
                runCatching {
                    val rows = contentResolver.delete(Uri.parse(u), null, null)
                    if (rows > 0) {
                        count++
                    }
                }
            }
        }

        return mapOf(
            "successCount" to count,
            "deletedBytes" to bytesFreed,
        )
    }

    private fun openFile(path: String, uriStr: String, mimeType: String): Boolean = runCatching {
        val targetUri = if (uriStr.isNotBlank() && uriStr.startsWith("content://")) {
            Uri.parse(uriStr)
        } else if (path.isNotBlank() && File(path).exists()) {
            val f = File(path)
            runCatching {
                FileProvider.getUriForFile(this, "$packageName.fileprovider", f)
            }.getOrElse {
                Uri.fromFile(f)
            }
        } else if (uriStr.isNotBlank()) {
            Uri.parse(uriStr)
        } else {
            return false
        }

        val effectiveMime = mimeType.ifBlank {
            val ext = MimeTypeMap.getFileExtensionFromUrl(targetUri.toString())
            MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext.lowercase()) ?: "*/*"
        }

        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(targetUri, effectiveMime)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivity(intent)
        true
    }.getOrDefault(false)

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == MEDIA_PERM_REQUEST) {
            val granted = hasMediaPermissions()
            pendingMediaPermResult?.success(granted)
            pendingMediaPermResult = null
            appHubChannel?.invokeMethod("mediaPermissionsResult", granted)
        }
    }

    private fun openAllFilesAccess(): Boolean = runCatching {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val intent = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION).apply {
                data = Uri.parse("package:$packageName")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } else {
            false
        }
    }.getOrDefault(false)

    private fun findResidualFiles(
        targetPackages: List<String>,
        targetLabels: List<String>,
    ): Map<String, Any?> {
        val ext = Environment.getExternalStorageDirectory()
        val hasAllFiles = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            true
        }
        val installed = runCatching {
            packageManager.getInstalledPackages(0).map { it.packageName }.toSet()
        }.getOrDefault(emptySet())

        val items = ArrayList<Map<String, Any?>>()
        val seenPaths = HashSet<String>()
        val areas = listOf("Android/data", "Android/obb", "Android/media")

        fun addCandidate(dir: File, area: String, pkg: String) {
            if (!dir.exists() || !seenPaths.add(dir.absolutePath)) return
            val size = computeDirSize(dir, 0)
            items.add(
                mapOf(
                    "path" to dir.absolutePath,
                    "name" to dir.name,
                    "area" to area,
                    "packageName" to pkg,
                    "sizeBytes" to size,
                    "canDelete" to (dir.canWrite() || hasAllFiles),
                ),
            )
        }

        if (targetPackages.isNotEmpty()) {
            for (pkg in targetPackages) {
                val cleanPkg = pkg.trim()
                if (cleanPkg.isEmpty() || cleanPkg in installed || cleanPkg == packageName) continue
                for (area in areas) {
                    addCandidate(File(ext, "$area/$cleanPkg"), area, cleanPkg)
                }
            }
            for (rawLabel in targetLabels) {
                val label = rawLabel.trim()
                if (label.length < 4 || label.contains('/') || label.contains('\\')) continue
                val candidate = File(ext, label)
                if (candidate.exists() && candidate.isDirectory) {
                    addCandidate(candidate, "Internal", label)
                }
            }
        } else {
            for (area in areas) {
                val base = File(ext, area)
                val children = base.listFiles() ?: continue
                for (child in children) {
                    if (!child.isDirectory) continue
                    val name = child.name
                    if (!name.contains('.') || name.startsWith(".")) continue
                    if (name == packageName || name in installed) continue
                    addCandidate(child, area, name)
                }
            }
        }

        items.sortByDescending { (it["sizeBytes"] as? Long) ?: 0L }
        return mapOf(
            "items" to items,
            "hasAllFilesAccess" to hasAllFiles,
        )
    }

    private fun computeDirSize(file: File, depth: Int): Long {
        if (!file.exists()) return 0L
        if (file.isFile) return file.length()
        if (depth >= 5) return 0L
        var total = 0L
        val children = file.listFiles() ?: return 0L
        for (c in children) {
            total += if (c.isDirectory) computeDirSize(c, depth + 1) else c.length()
        }
        return total
    }

    private fun deleteResidualPaths(paths: List<String>): Map<String, Any?> {
        val extRoot = Environment.getExternalStorageDirectory().absolutePath
        var deletedCount = 0
        var freedBytes = 0L
        val failedPaths = ArrayList<String>()
        for (raw in paths) {
            val f = File(raw)
            if (!f.absolutePath.startsWith(extRoot)) {
                failedPaths.add(raw)
                continue
            }
            val size = computeDirSize(f, 0)
            val ok = runCatching { f.deleteRecursively() }.getOrDefault(false) && !f.exists()
            if (ok) {
                deletedCount++
                freedBytes += size
            } else {
                failedPaths.add(raw)
            }
        }
        return mapOf(
            "deletedCount" to deletedCount,
            "freedBytes" to freedBytes,
            "failedPaths" to failedPaths,
        )
    }

    @Deprecated("Uninstall activity result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == UNINSTALL_REQUEST) {
            val (pkg, pending) = pendingUninstall ?: return
            pendingUninstall = null
            pending.success(resultCode == RESULT_OK || !isPackageInstalled(pkg))
        }
    }

    override fun onDestroy() {
        DownloadForegroundService.actionListener = null
        pendingUninstall?.second?.success(false)
        pendingUninstall = null
        pendingMediaPermResult?.success(false)
        pendingMediaPermResult = null
        worker.shutdown()
        super.onDestroy()
    }

    companion object {
        private const val UNINSTALL_REQUEST = 10
        private const val MEDIA_PERM_REQUEST = 9021
        private const val DOWNLOAD_PREFS = "hub_downloads"
        private const val DOWNLOAD_IDS_KEY = "tracked_ids"
        private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
        private const val HUB_KEY_ALIAS = "icedragon_hub_secrets_v1"
        private const val HUB_SECURE_PREFS = "hub_secure"
        private const val GCM_IV_LEN = 12
    }
}
