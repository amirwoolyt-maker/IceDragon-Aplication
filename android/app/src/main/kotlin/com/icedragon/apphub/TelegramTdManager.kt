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
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.drinkless.tdlib.TdApi
import java.io.File
import java.util.concurrent.ConcurrentHashMap

/**
 * Direct Telegram MTProto client using TDLib (no 20 MB / 50 MB Bot API cap).
 * Supports phone normalization (+98), internal SOCKS5/HTTP/MTProto proxy,
 * timeouts so the UI never freezes, and browsing either @Omnixapp_bot or Saved Messages.
 */
class TelegramTdManager(private val context: Context) {

    private val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Volatile private var client: TdClient? = null
    @Volatile private var authState: String = "unconfigured"
    @Volatile private var connectionState: String = "connecting"
    @Volatile private var lastError: String = ""
    @Volatile private var meName: String = ""
    @Volatile private var meChatId: Long = 0L
    @Volatile private var botChatId: Long = 0L
    @Volatile private var pendingReinit: Boolean = false

    private val fileStates = ConcurrentHashMap<Int, TdApi.File>()
    private val requestedNames = ConcurrentHashMap<Int, String>()
    private val exportedUris = ConcurrentHashMap<Int, String>()

    init {
        val (id, hash) = resolveCredentials()
        if (id > 0 && hash.isNotBlank()) {
            start(id, hash)
        }
    }

    private fun resolveCredentials(): Pair<Int, String> {
        val buildId = BuildConfig.TELEGRAM_API_ID
        val buildHash = BuildConfig.TELEGRAM_API_HASH
        val savedId = if (buildId > 0) buildId else prefs.getInt(KEY_API_ID, 0)
        val savedHash = if (buildHash.isNotBlank()) buildHash else prefs.getString(KEY_API_HASH, "").orEmpty()
        return savedId to savedHash.trim()
    }

    fun getState(): Map<String, Any?> {
        val (apiId, apiHash) = resolveCredentials()
        val proxyServer = prefs.getString(KEY_PROXY_SERVER, "").orEmpty()
        val proxyPort = prefs.getInt(KEY_PROXY_PORT, 0)
        val proxyType = prefs.getString(KEY_PROXY_TYPE, "").orEmpty()
        return mapOf(
            "authState" to authState,
            "connectionState" to connectionState,
            "error" to lastError,
            "meName" to meName,
            "hasCredentials" to (apiId > 0 && apiHash.isNotBlank()),
            "apiId" to apiId,
            "hasProxy" to (proxyServer.isNotBlank() && proxyPort > 0),
            "proxyServer" to proxyServer,
            "proxyPort" to proxyPort,
            "proxyType" to proxyType,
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
        connectionState = "connecting"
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
                applySavedProxy(tdClient)
                tdClient.updates.collect { update ->
                    when (update) {
                        is TdApi.UpdateAuthorizationState -> handleAuthState(update.authorizationState)
                        is TdApi.UpdateConnectionState -> handleConnectionState(update.state)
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

    fun normalizePhone(raw: String): String {
        val ascii = raw.map { ch ->
            when (ch) {
                in '۰'..'۹' -> ('0'.code + (ch.code - '۰'.code)).toChar()
                in '٠'..'٩' -> ('0'.code + (ch.code - '٠'.code)).toChar()
                else -> ch
            }
        }.joinToString("")

        var cleaned = ascii.trim().replace(Regex("[\\s\\-()._]"), "")
        if (cleaned.startsWith("00")) {
            cleaned = "+" + cleaned.substring(2)
        }
        if (cleaned.matches(Regex("^9\\d{9}$"))) {
            return "+98$cleaned"
        }
        if (cleaned.matches(Regex("^09\\d{9}$"))) {
            return "+98" + cleaned.substring(1)
        }
        if (cleaned.matches(Regex("^989\\d{9}$"))) {
            return "+$cleaned"
        }
        if (!cleaned.startsWith("+") && cleaned.matches(Regex("^\\d{10,15}$"))) {
            return "+$cleaned"
        }
        return cleaned
    }

    fun sendPhone(phone: String): String? {
        val normalized = normalizePhone(phone)
        if (!normalized.matches(Regex("^\\+\\d{8,15}$"))) {
            val msg = "شماره موبایل معتبر نیست (مثال: 9123456789 یا +989123456789)"
            lastError = msg
            return msg
        }
        lastError = ""
        return runSend(timeoutMs = 22_000L) {
            TdApi.SetAuthenticationPhoneNumber(normalized, null)
        }
    }

    fun sendCode(code: String): String? {
        val cleaned = normalizeDigits(code).trim()
        if (cleaned.isEmpty()) return "کد تأیید را وارد کنید"
        lastError = ""
        return runSend(timeoutMs = 20_000L) {
            TdApi.CheckAuthenticationCode(cleaned)
        }
    }

    fun resendCode(): String? {
        lastError = ""
        return runSend(timeoutMs = 20_000L) {
            TdApi.ResendAuthenticationCode(TdApi.ResendCodeReasonUserRequest())
        }
    }

    fun sendPassword(password: String): String? {
        if (password.isEmpty()) return "رمز دو مرحله‌ای را وارد کنید"
        lastError = ""
        return runSend(timeoutMs = 20_000L) {
            TdApi.CheckAuthenticationPassword(password)
        }
    }

    fun resetAuth(): Boolean {
        val c = client ?: return false
        lastError = ""
        return runCatching {
            pendingReinit = true
            runBlocking(Dispatchers.IO) {
                withTimeout(10_000L) {
                    if (authState == "ready") {
                        c.send(TdApi.LogOut())
                    } else {
                        c.send(TdApi.Close())
                    }
                }
            }
            meName = ""
            meChatId = 0L
            botChatId = 0L
            true
        }.getOrElse {
            File(context.filesDir, "tdlib").deleteRecursively()
            client = null
            authState = "closed"
            val (id, hash) = resolveCredentials()
            if (id > 0 && hash.isNotBlank()) start(id, hash)
            true
        }
    }

    fun logout(): Boolean = resetAuth()

    fun setProxy(
        type: String,
        server: String,
        port: Int,
        username: String = "",
        password: String = "",
        secret: String = "",
    ): String? {
        val c = client ?: return "کلاینت تلگرام آماده نیست"
        lastError = ""
        if (type == "none" || server.isBlank() || port <= 0) {
            prefs.edit()
                .remove(KEY_PROXY_SERVER)
                .remove(KEY_PROXY_PORT)
                .remove(KEY_PROXY_TYPE)
                .remove(KEY_PROXY_USER)
                .remove(KEY_PROXY_PASS)
                .remove(KEY_PROXY_SECRET)
                .apply()
            return runSend(timeoutMs = 10_000L) { TdApi.DisableProxy() }
        }

        prefs.edit()
            .putString(KEY_PROXY_TYPE, type)
            .putString(KEY_PROXY_SERVER, server.trim())
            .putInt(KEY_PROXY_PORT, port)
            .putString(KEY_PROXY_USER, username.trim())
            .putString(KEY_PROXY_PASS, password)
            .putString(KEY_PROXY_SECRET, secret.trim())
            .apply()

        val proxyType = buildProxyType(type, username, password, secret)
        return runSend(timeoutMs = 12_000L) {
            TdApi.AddProxy(
                TdApi.Proxy(server.trim(), port, proxyType),
                true,
                "",
            )
        }
    }

    private suspend fun applySavedProxy(tdClient: TdClient) {
        val server = prefs.getString(KEY_PROXY_SERVER, "").orEmpty()
        val port = prefs.getInt(KEY_PROXY_PORT, 0)
        val type = prefs.getString(KEY_PROXY_TYPE, "").orEmpty()
        if (server.isBlank() || port <= 0 || type.isBlank()) return
        val user = prefs.getString(KEY_PROXY_USER, "").orEmpty()
        val pass = prefs.getString(KEY_PROXY_PASS, "").orEmpty()
        val secret = prefs.getString(KEY_PROXY_SECRET, "").orEmpty()
        runCatching {
            tdClient.awaitInit()
            tdClient.send(
                TdApi.AddProxy(
                    TdApi.Proxy(server, port, buildProxyType(type, user, pass, secret)),
                    true,
                    "",
                ),
            )
        }
    }

    private fun buildProxyType(
        type: String,
        username: String,
        password: String,
        secret: String,
    ): TdApi.ProxyType = when (type.lowercase()) {
        "mtproto" -> TdApi.ProxyTypeMtproto(secret.trim())
        "http" -> TdApi.ProxyTypeHttp(username.trim(), password, false)
        else -> TdApi.ProxyTypeSocks5(username.trim(), password)
    }

    fun listSavedFiles(chatMode: String = "bot"): List<Map<String, Any?>> {
        val c = client ?: return emptyList()
        if (authState != "ready") return emptyList()
        return runCatching {
            runBlocking(Dispatchers.IO) {
                withTimeout(15_000L) {
                    if (meChatId == 0L || meName.isBlank()) {
                        val me = c.send(TdApi.GetMe()) as? TdApi.User
                        if (me != null) {
                            meChatId = me.id
                            meName = listOf(me.firstName, me.lastName).filter { it.isNotBlank() }.joinToString(" ")
                        }
                    }

                    val targetId = if (chatMode == "saved") {
                        meChatId
                    } else {
                        if (botChatId == 0L) {
                            val botChat = runCatching {
                                c.send(TdApi.SearchPublicChat(BOT_USERNAME)) as? TdApi.Chat
                            }.getOrNull()
                            if (botChat != null) botChatId = botChat.id
                        }
                        if (botChatId != 0L) botChatId else meChatId
                    }

                    if (targetId == 0L) return@withTimeout emptyList()
                    val history = c.send(TdApi.GetChatHistory(targetId, 0L, 0, 50, false)) as? TdApi.Messages
                        ?: return@withTimeout emptyList()

                    history.messages.mapNotNull { msg -> extractMediaItem(msg) }
                }
            }
        }.getOrElse {
            lastError = it.message ?: "خطا در دریافت لیست فایل‌های تلگرام"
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
                lastError = it.message ?: "دانلود تلگرام ناموفق بود"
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

    private fun <T : TdApi.Object> runSend(
        timeoutMs: Long = 22_000L,
        build: () -> TdApi.Function<T>,
    ): String? {
        val c = client ?: return "کلاینت تلگرام راه‌اندازی نشده است"
        return try {
            runBlocking(Dispatchers.IO) {
                withTimeout(timeoutMs) {
                    c.awaitInit()
                    c.send(build())
                }
            }
            null
        } catch (_: TimeoutCancellationException) {
            val msg =
                "پاسخی از سرور تلگرام دریافت نشد. اگر بدون فیلترشکن هستید، VPN روشن کنید یا در همین بخش پروکسی تلگرام تنظیم کنید."
            lastError = msg
            msg
        } catch (t: Throwable) {
            val msg = friendlyError(t.message)
            lastError = msg
            msg
        }
    }

    private fun friendlyError(raw: String?): String {
        val text = raw?.trim().orEmpty()
        if (text.isEmpty()) return "درخواست تلگرام ناموفق بود"
        return when {
            text.contains("PHONE_NUMBER_INVALID", ignoreCase = true) ->
                "شماره موبایل نامعتبر است. لطفاً شماره را با فرمت صحیح (مثلاً +989123456789) وارد کنید."
            text.contains("PHONE_NUMBER_FLOOD", ignoreCase = true) ||
                text.contains("FLOOD_WAIT", ignoreCase = true) ->
                "تعداد درخواست زیاد بوده است ($text). لطفاً کمی بعد دوباره امتحان کنید."
            text.contains("PHONE_CODE_INVALID", ignoreCase = true) ->
                "کد وارد شده اشتباه است."
            text.contains("PHONE_CODE_EXPIRED", ignoreCase = true) ->
                "کد منقضی شده است. روی ارسال مجدد کد بزنید."
            text.contains("PASSWORD_HASH_INVALID", ignoreCase = true) ->
                "رمز دو مرحله‌ای اشتباه است."
            else -> text
        }
    }

    private fun handleConnectionState(state: TdApi.ConnectionState) {
        connectionState = when (state) {
            is TdApi.ConnectionStateWaitingForNetwork -> "waiting_network"
            is TdApi.ConnectionStateConnecting -> "connecting"
            is TdApi.ConnectionStateConnectingToProxy -> "connecting_proxy"
            is TdApi.ConnectionStateUpdating -> "updating"
            is TdApi.ConnectionStateReady -> "ready"
            else -> "connecting"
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
                            meChatId = me.id
                            meName = listOf(me.firstName, me.lastName).filter { it.isNotBlank() }.joinToString(" ")
                        }
                    }
                }
                "ready"
            }
            is TdApi.AuthorizationStateClosed -> {
                if (pendingReinit) {
                    pendingReinit = false
                    client = null
                    val (id, hash) = resolveCredentials()
                    if (id > 0 && hash.isNotBlank()) {
                        scope.launch { start(id, hash) }
                    }
                }
                "closed"
            }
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
                put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/Omnix")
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
            "Omnix",
        ).apply { mkdirs() }
        val dest = File(dir, fileName)
        source.inputStream().use { input -> dest.outputStream().use { out -> input.copyTo(out, 32 * 1024) } }
        return Uri.fromFile(dest).toString()
    }

    private fun normalizeDigits(raw: String): String = raw.map { ch ->
        when (ch) {
            in '۰'..'۹' -> ('0'.code + (ch.code - '۰'.code)).toChar()
            in '٠'..'٩' -> ('0'.code + (ch.code - '٠'.code)).toChar()
            else -> ch
        }
    }.joinToString("")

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
        private const val KEY_PROXY_TYPE = "proxy_type"
        private const val KEY_PROXY_SERVER = "proxy_server"
        private const val KEY_PROXY_PORT = "proxy_port"
        private const val KEY_PROXY_USER = "proxy_user"
        private const val KEY_PROXY_PASS = "proxy_pass"
        private const val KEY_PROXY_SECRET = "proxy_secret"
        private const val BOT_USERNAME = "Omnixapp_bot"
    }
}
