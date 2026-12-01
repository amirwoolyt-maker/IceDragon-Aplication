package com.icedragon.apphub

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import io.github.tdlibandroid.ktx.TdClient
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.drinkless.tdlib.TdApi
import java.io.File
import java.util.concurrent.ConcurrentHashMap

/**
 * Direct Telegram MTProto client using TDLib (no 20 MB / 50 MB Bot API cap).
 * Users sign in once inside the app and can download any media forwarded to
 * Saved Messages (or recent chats) up to Telegram's 2 GB / 4 GB limit.
 */
class TelegramTdManager(private val context: Context) {

    private val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Volatile private var client: TdClient? = null
    @Volatile private var authState: String = "unconfigured"
    @Volatile private var lastError: String = ""
    @Volatile private var meName: String = ""
    @Volatile private var targetChatId: Long = 0L

    private val fileStates = ConcurrentHashMap<Int, TdApi.File>()
    private val requestedNames = ConcurrentHashMap<Int, String>()
    private val exportedUris = ConcurrentHashMap<Int, String>()

    init {
        val buildId = BuildConfig.TELEGRAM_API_ID
        val buildHash = BuildConfig.TELEGRAM_API_HASH
        val savedId = if (buildId > 0) buildId else prefs.getInt(KEY_API_ID, 0)
        val savedHash = if (buildHash.isNotBlank()) buildHash else prefs.getString(KEY_API_HASH, "").orEmpty()
        if (savedId > 0 && savedHash.isNotBlank()) {
            start(savedId, savedHash)
        }
    }

    fun getState(): Map<String, Any?> {
        val hasBuildCreds = BuildConfig.TELEGRAM_API_ID > 0 && BuildConfig.TELEGRAM_API_HASH.isNotBlank()
        val hasSavedCreds = prefs.getInt(KEY_API_ID, 0) > 0 && !prefs.getString(KEY_API_HASH, "").isNullOrBlank()
        return mapOf(
            "authState" to authState,
            "error" to lastError,
            "meName" to meName,
            "hasCredentials" to (hasBuildCreds || hasSavedCreds),
            "apiId" to (if (hasBuildCreds) BuildConfig.TELEGRAM_API_ID else prefs.getInt(KEY_API_ID, 0)),
        )
    }

    @Synchronized
    fun start(apiId: Int, apiHash: String): Map<String, Any?> {
        if (apiId <= 0 || apiHash.isBlank()) {
            lastError = "Invalid API ID or API Hash"
            return getState()
        }
        prefs.edit()
            .putInt(KEY_API_ID, apiId)
            .putString(KEY_API_HASH, apiHash.trim())
            .apply()

        if (client != null && authState != "closed" && authState != "error") {
            return getState()
        }

        lastError = ""
        authState = "connecting"
        try {
            System.loadLibrary("tdjni")
            val tdDir = File(context.filesDir, "tdlib").apply { mkdirs() }
            val tdClient = TdClient(
                filesDir = tdDir.absolutePath,
                apiId = apiId,
                apiHash = apiHash.trim(),
            )
            client = tdClient
            tdClient.init()

            scope.launch {
                tdClient.updates.collect { update ->
                    when (update) {
                        is TdApi.UpdateAuthorizationState -> handleAuthState(update.authorizationState)
                        is TdApi.UpdateFile -> handleFileUpdate(update.file)
                    }
                }
            }
        } catch (t: Throwable) {
            authState = "error"
            lastError = t.message ?: "TDLib initialization failed"
        }
        return getState()
    }

    fun sendPhone(phone: String): String? {
        var normalized = phone.trim().replace(Regex("[\\s\\-()]"), "")
        if (normalized.startsWith("09") && normalized.length == 11) {
            normalized = "+98" + normalized.substring(1)
        } else if (normalized.startsWith("989") && normalized.length == 12) {
            normalized = "+$normalized"
        }
        return runSend {
            TdApi.SetAuthenticationPhoneNumber(normalized, null)
        }
    }

    fun sendCode(code: String): String? = runSend {
        TdApi.CheckAuthenticationCode(code.trim())
    }

    fun sendPassword(password: String): String? = runSend {
        TdApi.CheckAuthenticationPassword(password)
    }

    fun logout(): Boolean {
        val c = client ?: return false
        return runCatching {
            runBlocking(Dispatchers.IO) { c.send(TdApi.LogOut()) }
            meName = ""
            targetChatId = 0L
            true
        }.getOrDefault(false)
    }

    fun listSavedFiles(): List<Map<String, Any?>> {
        val c = client ?: return emptyList()
        if (authState != "ready") return emptyList()
        return runCatching {
            runBlocking(Dispatchers.IO) {
                if (meName.isBlank()) {
                    val me = c.send(TdApi.GetMe()) as? TdApi.User
                    if (me != null) {
                        meName = listOf(me.firstName, me.lastName).filter { it.isNotBlank() }.joinToString(" ")
                        if (targetChatId == 0L) targetChatId = me.id
                    }
                }
                val botChat = runCatching {
                    c.send(TdApi.SearchPublicChat(BOT_USERNAME)) as? TdApi.Chat
                }.getOrNull()
                if (botChat != null) {
                    targetChatId = botChat.id
                }
                if (targetChatId == 0L) return@runBlocking emptyList()

                val history = c.send(TdApi.GetChatHistory(targetChatId, 0L, 0, 40, false)) as? TdApi.Messages
                    ?: return@runBlocking emptyList()

                history.messages.mapNotNull { msg -> extractMediaItem(msg) }
            }
        }.getOrElse {
            lastError = it.message ?: "Failed to load Telegram messages"
            emptyList()
        }
    }

    fun downloadFile(fileId: Int, fileName: String): Boolean {
        val c = client ?: return false
        if (fileId <= 0) return false
        if (fileName.isNotBlank()) {
            requestedNames[fileId] = sanitizeFileName(fileName)
        }
        scope.launch {
            runCatching {
                val f = c.send(TdApi.DownloadFile(fileId, 32, 0L, 0L, false)) as? TdApi.File
                if (f != null) handleFileUpdate(f)
            }.onFailure {
                lastError = it.message ?: "Telegram download failed"
            }
        }
        return true
    }

    fun cancelDownload(fileId: Int): Boolean {
        val c = client ?: return false
        if (fileId <= 0) return false
        scope.launch {
            runCatching { c.send(TdApi.CancelDownloadFile(fileId, false)) }
        }
        return true
    }

    private fun <T : TdApi.Object> runSend(build: () -> TdApi.Function<T>): String? {
        val c = client ?: return "TDLib client is not started"
        return try {
            runBlocking(Dispatchers.IO) {
                c.awaitInit()
                c.send(build())
            }
            null
        } catch (t: Throwable) {
            t.message ?: "Request failed"
        }
    }

    private fun handleAuthState(state: TdApi.AuthorizationState) {
        authState = when (state) {
            is TdApi.AuthorizationStateWaitPhoneNumber -> "wait_phone"
            is TdApi.AuthorizationStateWaitCode -> "wait_code"
            is TdApi.AuthorizationStateWaitPassword -> "wait_password"
            is TdApi.AuthorizationStateReady -> {
                scope.launch {
                    runCatching {
                        val me = client?.send(TdApi.GetMe()) as? TdApi.User
                        if (me != null) {
                            targetChatId = me.id
                            meName = listOf(me.firstName, me.lastName).filter { it.isNotBlank() }.joinToString(" ")
                        }
                    }
                }
                "ready"
            }
            is TdApi.AuthorizationStateClosed -> "closed"
            is TdApi.AuthorizationStateLoggingOut -> "logging_out"
            else -> "connecting"
        }
    }

    private fun handleFileUpdate(file: TdApi.File) {
        fileStates[file.id] = file
        if (file.local.isDownloadingCompleted && file.local.path.isNotBlank() && !exportedUris.containsKey(file.id)) {
            val name = requestedNames[file.id] ?: File(file.local.path).name
            runCatching {
                val uri = exportToDownloads(File(file.local.path), name)
                exportedUris[file.id] = uri
            }
        }
    }

    private fun extractMediaItem(msg: TdApi.Message): Map<String, Any?>? {
        val (file, name, kind) = when (val content = msg.content) {
            is TdApi.MessageDocument -> Triple(
                content.document.document,
                content.document.fileName.ifBlank { "document_${msg.id}" },
                "document",
            )
            is TdApi.MessageVideo -> Triple(
                content.video.video,
                content.video.fileName.ifBlank { "video_${msg.id}.mp4" },
                "video",
            )
            is TdApi.MessageAudio -> Triple(
                content.audio.audio,
                content.audio.fileName.ifBlank { "audio_${msg.id}.mp3" },
                "audio",
            )
            is TdApi.MessageAnimation -> Triple(
                content.animation.animation,
                content.animation.fileName.ifBlank { "animation_${msg.id}.mp4" },
                "animation",
            )
            is TdApi.MessagePhoto -> {
                val largest = content.photo.sizes.lastOrNull()?.photo ?: return null
                Triple(largest, "photo_${msg.id}.jpg", "photo")
            }
            else -> return null
        }

        val liveFile = fileStates[file.id] ?: file
        val cleanName = sanitizeFileName(name)
        requestedNames.putIfAbsent(liveFile.id, cleanName)
        return mapOf(
            "messageId" to msg.id,
            "fileId" to liveFile.id,
            "fileName" to cleanName,
            "kind" to kind,
            "size" to (liveFile.size.takeIf { it > 0 } ?: liveFile.expectedSize),
            "downloadedSize" to liveFile.local.downloadedSize,
            "isDownloading" to liveFile.local.isDownloadingActive,
            "isCompleted" to liveFile.local.isDownloadingCompleted,
            "localUri" to (exportedUris[liveFile.id] ?: liveFile.local.path),
        )
    }

    private fun exportToDownloads(source: File, fileName: String): String {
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
                ?: return Uri.fromFile(source).toString()
            resolver.openOutputStream(uri)?.use { out ->
                source.inputStream().use { input -> input.copyTo(out, 32 * 1024) }
            }
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return uri.toString()
        }

        val dir = File(
            context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS),
            "IceDragonHub",
        ).apply { mkdirs() }
        val dest = File(dir, fileName)
        source.inputStream().use { input -> dest.outputStream().use { out -> input.copyTo(out, 32 * 1024) } }
        return Uri.fromFile(dest).toString()
    }

    private fun sanitizeFileName(raw: String): String =
        raw.map { ch -> if (ch.isLetterOrDigit() || ch in " ._-()") ch else '_' }
            .joinToString("")
            .trim()
            .trim('.')
            .ifBlank { "telegram_file" }

    companion object {
        private const val PREFS_NAME = "icedragon_tdlib_prefs"
        private const val KEY_API_ID = "api_id"
        private const val KEY_API_HASH = "api_hash"
        private const val BOT_USERNAME = "Omnixapp_bot"
    }
}
