package com.icedragon.apphub

import android.content.Context
import android.net.Uri
import io.github.tdlibandroid.ktx.TdClient
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import org.drinkless.tdlib.TdApi
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URLDecoder
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * Direct Telegram MTProto client using TDLib (no 20 MB / 50 MB Bot API cap).
 * Supports phone normalization (+98), 2FA password hints, Multi-Proxy Manager
 * (direct link parsing, PingProxy speed test & auto-best proxy), @Omnixapp_bot &
 * Saved Messages browsing, foreground background downloads, rename & full file cleanup.
 */
class TelegramTdManager(private val context: Context) {

    private val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Volatile
    private var client: TdClient? = null

    @Volatile
    private var authState: String = "uninitialized"

    @Volatile
    private var connectionState: String = "waiting_network"

    @Volatile
    private var lastError: String = ""

    @Volatile
    private var passwordHint: String = ""

    @Volatile
    private var hasRecoveryEmail: Boolean = false

    @Volatile
    private var meName: String = ""

    @Volatile
    private var meChatId: Long = 0L

    @Volatile
    private var botChatId: Long = 0L

    @Volatile
    private var pendingReinit: Boolean = false

    private val fileStates = ConcurrentHashMap<Int, TdApi.File>()
    private val exportedUris = ConcurrentHashMap<Int, String>()
    private val requestedNames = ConcurrentHashMap<Int, String>()

    init {
        val (id, hash) = resolveCredentials()
        if (id > 0 && hash.isNotBlank()) {
            start(id, hash)
        }
    }

    data class ProxyProfile(
        val id: String,
        val server: String,
        val port: Int,
        val type: String, // socks5 | http | mtproto
        val user: String = "",
        val pass: String = "",
        val secret: String = "",
        val pingMs: Long = 0L,
        val enabled: Boolean = false,
    ) {
        fun toMap(): Map<String, Any?> = mapOf(
            "id" to id,
            "server" to server,
            "port" to port,
            "type" to type,
            "user" to user,
            "pass" to pass,
            "secret" to secret,
            "pingMs" to pingMs,
            "enabled" to enabled,
        )

        fun toJson(): JSONObject = JSONObject().apply {
            put("id", id)
            put("server", server)
            put("port", port)
            put("type", type)
            put("user", user)
            put("pass", pass)
            put("secret", secret)
            put("pingMs", pingMs)
            put("enabled", enabled)
        }

        fun toHttpProxySpec(): String = when (type) {
            "socks5", "http" -> {
                val auth = if (user.isNotBlank()) "$user:$pass@" else ""
                "$type://$auth$server:$port"
            }
            else -> ""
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
            "passwordHint" to passwordHint,
            "hasRecoveryEmail" to hasRecoveryEmail,
            "meName" to meName,
            "hasCredentials" to (apiId > 0 && apiHash.isNotBlank()),
            "apiId" to apiId,
            "hasProxy" to (proxyServer.isNotBlank() && proxyPort > 0),
            "proxyServer" to proxyServer,
            "proxyPort" to proxyPort,
            "proxyType" to proxyType,
            "httpProxySpec" to activeHttpProxySpec(),
            "proxyCount" to loadProxyProfiles().size,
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
        val ascii = normalizeDigits(raw)
        var cleaned = ascii.trim().replace(Regex("[\\s\\-()._]"), "")
        if (cleaned.startsWith("00")) {
            cleaned = "+" + cleaned.substring(2)
        }
        if (cleaned.matches(Regex("^9\\d{9}$"))) {
            cleaned = "+98$cleaned"
        } else if (cleaned.matches(Regex("^09\\d{9}$"))) {
            cleaned = "+98" + cleaned.substring(1)
        } else if (cleaned.matches(Regex("^989\\d{9}$"))) {
            cleaned = "+$cleaned"
        } else if (!cleaned.startsWith("+") && cleaned.matches(Regex("^\\d{8,15}$"))) {
            cleaned = "+$cleaned"
        }
        return cleaned
    }

    fun sendPhone(phone: String): String? {
        val normalized = normalizePhone(phone)
        if (!normalized.startsWith("+") || normalized.length < 8) {
            lastError = "شماره موبایل نامعتبر است (مثال: 09123456789 یا +989123456789)"
            return lastError
        }
        lastError = ""
        return runSend(timeoutMs = 25_000L) {
            TdApi.SetAuthenticationPhoneNumber(normalized, null)
        }
    }

    fun sendCode(code: String): String? {
        val cleanCode = normalizeDigits(code).replace(Regex("[^0-9]"), "")
        if (cleanCode.length < 4) {
            lastError = "کد تأیید ۵ رقمی تلگرام را کامل وارد کنید"
            return lastError
        }
        lastError = ""
        return runSend(timeoutMs = 20_000L) {
            TdApi.CheckAuthenticationCode(cleanCode)
        }
    }

    fun resendCode(): String? {
        lastError = ""
        return runSend(timeoutMs = 20_000L) {
            TdApi.ResendAuthenticationCode(TdApi.ResendCodeReasonUserRequest())
        }
    }

    fun sendPassword(password: String): String? {
        if (password.isEmpty()) {
            lastError = "رمز دو مرحله‌ای را وارد کنید"
            return lastError
        }
        lastError = ""
        return runSend(timeoutMs = 20_000L) {
            TdApi.CheckAuthenticationPassword(password)
        }
    }

    fun resetAuth(): Boolean {
        val c = client
        fileStates.clear()
        exportedUris.clear()
        requestedNames.clear()
        DownloadForegroundService.updateSource(context, "tg", 0)
        if (c != null) {
            pendingReinit = true
            runCatching {
                runBlocking(Dispatchers.IO) {
                    withTimeout(6_000L) {
                        c.awaitInit()
                        if (authState == "ready") {
                            c.send(TdApi.LogOut())
                        } else {
                            c.send(TdApi.Close())
                        }
                    }
                }
            }
        }
        client = null
        authState = "uninitialized"
        passwordHint = ""
        hasRecoveryEmail = false
        lastError = ""
        meName = ""
        meChatId = 0L
        botChatId = 0L
        runCatching { File(context.filesDir, "tdlib").deleteRecursively() }
        return true
    }

    fun logout(): Boolean = resetAuth()

    // -------------------- Multi-Proxy & Link Parser Manager --------------------

    fun listProxies(): List<Map<String, Any?>> =
        loadProxyProfiles().map { it.toMap() }

    fun activeHttpProxySpec(): String {
        val active = loadProxyProfiles().firstOrNull { it.enabled }
        if (active != null) return active.toHttpProxySpec()
        val type = prefs.getString(KEY_PROXY_TYPE, "").orEmpty()
        val server = prefs.getString(KEY_PROXY_SERVER, "").orEmpty()
        val port = prefs.getInt(KEY_PROXY_PORT, 0)
        val user = prefs.getString(KEY_PROXY_USER, "").orEmpty()
        val pass = prefs.getString(KEY_PROXY_PASS, "").orEmpty()
        if (server.isBlank() || port <= 0) return ""
        return ProxyProfile("legacy", server, port, type, user, pass).toHttpProxySpec()
    }

    fun addProxyLinksBatch(rawText: String, autoEnableFirst: Boolean = true): List<Map<String, Any?>> {
        val tokens = rawText
            .split('\n', '\r', ' ', ',', ';')
            .map { it.trim() }
            .filter { it.isNotBlank() }

        val existing = loadProxyProfiles().toMutableList()
        var firstAddedId: String? = null
        for (token in tokens) {
            val parsed = parseProxyLink(token) ?: continue
            val dupIdx = existing.indexOfFirst {
                it.server.equals(parsed.server, ignoreCase = true) &&
                    it.port == parsed.port &&
                    it.type == parsed.type
            }
            if (dupIdx >= 0) {
                existing[dupIdx] = parsed.copy(id = existing[dupIdx].id, enabled = existing[dupIdx].enabled)
                if (firstAddedId == null) firstAddedId = existing[dupIdx].id
            } else {
                existing.add(parsed)
                if (firstAddedId == null) firstAddedId = parsed.id
            }
        }
        saveProxyProfiles(existing)
        if (autoEnableFirst && firstAddedId != null && existing.none { it.enabled }) {
            activateProxyById(firstAddedId)
        }
        return loadProxyProfiles().map { it.toMap() }
    }

    fun setProxy(
        type: String,
        server: String,
        port: Int,
        user: String = "",
        pass: String = "",
        secret: String = "",
    ): String? {
        if (type == "none" || server.isBlank() || port <= 0) {
            clearLegacyProxy()
            val updated = loadProxyProfiles().map { it.copy(enabled = false) }
            saveProxyProfiles(updated)
            val c = client ?: return null
            return runSend(timeoutMs = 10_000L) { TdApi.DisableProxy() }
        }

        val list = loadProxyProfiles().toMutableList()
        val matchIdx = list.indexOfFirst {
            it.server.equals(server.trim(), ignoreCase = true) && it.port == port && it.type == type
        }
        val entry = ProxyProfile(
            id = if (matchIdx >= 0) list[matchIdx].id else UUID.randomUUID().toString(),
            server = server.trim(),
            port = port,
            type = type,
            user = user.trim(),
            pass = pass.trim(),
            secret = secret.trim(),
            enabled = true,
        )
        val normalized = list.map { it.copy(enabled = false) }.toMutableList()
        if (matchIdx >= 0) normalized[matchIdx] = entry else normalized.add(0, entry)
        saveProxyProfiles(normalized)
        saveLegacyProxy(entry)

        val c = client ?: return null
        val proxyType = buildProxyType(entry.type, entry.user, entry.pass, entry.secret)
            ?: return "نوع پروکسی نامعتبر است"
        lastError = ""
        return runSend(timeoutMs = 12_000L) {
            TdApi.AddProxy(TdApi.Proxy(entry.server, entry.port, proxyType), true, "")
        }
    }

    fun activateProxyById(id: String): Boolean {
        val list = loadProxyProfiles()
        val target = list.firstOrNull { it.id == id } ?: return false
        val updated = list.map { it.copy(enabled = it.id == id) }
        saveProxyProfiles(updated)
        saveLegacyProxy(target)

        val c = client ?: return true
        val proxyType = buildProxyType(target.type, target.user, target.pass, target.secret) ?: return false
        val err = runSend(timeoutMs = 10_000L) {
            TdApi.AddProxy(TdApi.Proxy(target.server, target.port, proxyType), true, "")
        }
        return err == null
    }

    fun removeProxyById(id: String): Boolean {
        val list = loadProxyProfiles()
        val wasEnabled = list.firstOrNull { it.id == id }?.enabled == true
        val remaining = list.filterNot { it.id == id }
        saveProxyProfiles(remaining)
        if (wasEnabled) {
            clearLegacyProxy()
            client?.let { c -> runCatching { runBlocking(Dispatchers.IO) { withTimeout(5_000L) { c.send(TdApi.DisableProxy()) } } } }
        }
        return true
    }

    /**
     * Tests latency (TDLib PingProxy with TCP connect fallback) across all saved proxies
     * and automatically activates the fastest working proxy.
     */
    fun testAndSelectBestProxy(): Map<String, Any?> {
        val list = loadProxyProfiles()
        if (list.isEmpty()) {
            return mapOf("proxies" to emptyList<Any>(), "bestId" to "", "bestPingMs" to -1L)
        }

        val c = client
        val measured = runBlocking(Dispatchers.IO) {
            list.map { p ->
                async {
                    val latency = measureProxyPingMs(c, p)
                    p.copy(pingMs = latency)
                }
            }.awaitAll()
        }

        val best = measured.filter { it.pingMs > 0L }.minByOrNull { it.pingMs }
        val finalList = if (best != null) {
            measured.map { it.copy(enabled = it.id == best.id) }
        } else {
            measured
        }
        saveProxyProfiles(finalList)

        if (best != null) {
            saveLegacyProxy(best)
            if (c != null) {
                val pType = buildProxyType(best.type, best.user, best.pass, best.secret)
                if (pType != null) {
                    runCatching {
                        runBlocking(Dispatchers.IO) {
                            withTimeout(8_000L) {
                                c.send(TdApi.AddProxy(TdApi.Proxy(best.server, best.port, pType), true, ""))
                            }
                        }
                    }
                }
            }
        }

        return mapOf(
            "proxies" to finalList.sortedBy { if (it.pingMs > 0L) it.pingMs else Long.MAX_VALUE }.map { it.toMap() },
            "bestId" to (best?.id ?: ""),
            "bestPingMs" to (best?.pingMs ?: -1L),
        )
    }

    private suspend fun measureProxyPingMs(tdClient: TdClient?, p: ProxyProfile): Long {
        if (tdClient != null) {
            val pType = buildProxyType(p.type, p.user, p.pass, p.secret)
            if (pType != null) {
                val tdPing = runCatching {
                    withTimeoutOrNull(4_000L) {
                        val res = tdClient.send(TdApi.PingProxy(TdApi.Proxy(p.server, p.port, pType)))
                        if (res is TdApi.Seconds) (res.seconds * 1000.0).toLong().coerceAtLeast(1L) else -1L
                    }
                }.getOrNull()
                if (tdPing != null && tdPing > 0L) return tdPing
            }
        }
        return runCatching {
            val startNs = System.nanoTime()
            Socket().use { sock ->
                sock.connect(InetSocketAddress(p.server, p.port), 3_500)
            }
            ((System.nanoTime() - startNs) / 1_000_000L).coerceAtLeast(1L)
        }.getOrDefault(-1L)
    }

    private fun parseProxyLink(raw: String): ProxyProfile? {
        val text = raw.trim()
        if (text.isBlank()) return null

        // tg://proxy?server=...&port=...&secret=... OR https://t.me/proxy?...
        if (text.contains("server=", ignoreCase = true) && text.contains("port=", ignoreCase = true)) {
            val normalizedUri = if (text.startsWith("t.me/", ignoreCase = true)) "https://$text" else text
            val uri = runCatching { Uri.parse(normalizedUri) }.getOrNull() ?: return null
            val server = uri.getQueryParameter("server")?.trim().orEmpty()
            val port = uri.getQueryParameter("port")?.toIntOrNull() ?: 0
            val secret = uri.getQueryParameter("secret")?.trim().orEmpty()
            val user = uri.getQueryParameter("user")?.trim().orEmpty()
            val pass = uri.getQueryParameter("pass")?.trim().orEmpty()
            if (server.isBlank() || port <= 0) return null
            val isSocks = normalizedUri.contains("socks", ignoreCase = true) || secret.isBlank()
            return ProxyProfile(
                id = UUID.randomUUID().toString(),
                server = server,
                port = port,
                type = if (!isSocks) "mtproto" else "socks5",
                user = user,
                pass = pass,
                secret = secret,
            )
        }

        // socks5://user:pass@host:port OR http://user:pass@host:port
        if (text.contains("://")) {
            val uri = runCatching { java.net.URI(text) }.getOrNull() ?: return null
            val scheme = uri.scheme?.lowercase().orEmpty()
            val host = uri.host ?: return null
            val port = uri.port
            if (port <= 0) return null
            val pType = when {
                scheme.startsWith("socks") -> "socks5"
                scheme == "http" || scheme == "https" -> "http"
                else -> return null
            }
            val ui = uri.userInfo.orEmpty().split(':', limit = 2)
            val user = if (ui.isNotEmpty() && ui[0].isNotBlank()) URLDecoder.decode(ui[0], "UTF-8") else ""
            val pass = if (ui.size > 1) URLDecoder.decode(ui[1], "UTF-8") else ""
            return ProxyProfile(
                id = UUID.randomUUID().toString(),
                server = host,
                port = port,
                type = pType,
                user = user,
                pass = pass,
            )
        }

        // host:port shorthand
        val parts = text.split(':', limit = 2)
        if (parts.size == 2) {
            val host = parts[0].trim()
            val port = parts[1].trim().toIntOrNull() ?: 0
            if (host.contains('.') && port > 0) {
                return ProxyProfile(
                    id = UUID.randomUUID().toString(),
                    server = host,
                    port = port,
                    type = "socks5",
                )
            }
        }
        return null
    }

    private fun loadProxyProfiles(): List<ProxyProfile> {
        val raw = prefs.getString(KEY_PROXIES_JSON, null)
        val arr = runCatching { if (raw != null) JSONArray(raw) else null }.getOrNull()
        val result = mutableListOf<ProxyProfile>()
        if (arr != null) {
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                result.add(
                    ProxyProfile(
                        id = o.optString("id", UUID.randomUUID().toString()),
                        server = o.optString("server"),
                        port = o.optInt("port"),
                        type = o.optString("type", "socks5"),
                        user = o.optString("user"),
                        pass = o.optString("pass"),
                        secret = o.optString("secret"),
                        pingMs = o.optLong("pingMs", 0L),
                        enabled = o.optBoolean("enabled", false),
                    ),
                )
            }
        }
        if (result.isEmpty()) {
            val legacyServer = prefs.getString(KEY_PROXY_SERVER, "").orEmpty()
            val legacyPort = prefs.getInt(KEY_PROXY_PORT, 0)
            if (legacyServer.isNotBlank() && legacyPort > 0) {
                result.add(
                    ProxyProfile(
                        id = "default_proxy",
                        server = legacyServer,
                        port = legacyPort,
                        type = prefs.getString(KEY_PROXY_TYPE, "socks5").orEmpty().ifBlank { "socks5" },
                        user = prefs.getString(KEY_PROXY_USER, "").orEmpty(),
                        pass = prefs.getString(KEY_PROXY_PASS, "").orEmpty(),
                        secret = prefs.getString(KEY_PROXY_SECRET, "").orEmpty(),
                        enabled = true,
                    ),
                )
            }
        }
        return result
    }

    private fun saveProxyProfiles(list: List<ProxyProfile>) {
        val arr = JSONArray()
        list.forEach { arr.put(it.toJson()) }
        prefs.edit().putString(KEY_PROXIES_JSON, arr.toString()).apply()
    }

    private fun saveLegacyProxy(p: ProxyProfile) {
        prefs.edit()
            .putString(KEY_PROXY_TYPE, p.type)
            .putString(KEY_PROXY_SERVER, p.server)
            .putInt(KEY_PROXY_PORT, p.port)
            .putString(KEY_PROXY_USER, p.user)
            .putString(KEY_PROXY_PASS, p.pass)
            .putString(KEY_PROXY_SECRET, p.secret)
            .apply()
    }

    private fun clearLegacyProxy() {
        prefs.edit()
            .remove(KEY_PROXY_TYPE)
            .remove(KEY_PROXY_SERVER)
            .remove(KEY_PROXY_PORT)
            .remove(KEY_PROXY_USER)
            .remove(KEY_PROXY_PASS)
            .remove(KEY_PROXY_SECRET)
            .apply()
    }

    private suspend fun applySavedProxy(tdClient: TdClient) {
        val server = prefs.getString(KEY_PROXY_SERVER, "").orEmpty()
        val port = prefs.getInt(KEY_PROXY_PORT, 0)
        val type = prefs.getString(KEY_PROXY_TYPE, "").orEmpty()
        val user = prefs.getString(KEY_PROXY_USER, "").orEmpty()
        val pass = prefs.getString(KEY_PROXY_PASS, "").orEmpty()
        val secret = prefs.getString(KEY_PROXY_SECRET, "").orEmpty()
        if (server.isBlank() || port <= 0 || type.isBlank()) return
        val proxyType = buildProxyType(type, user, pass, secret) ?: return
        runCatching {
            tdClient.awaitInit()
            tdClient.send(TdApi.AddProxy(TdApi.Proxy(server, port, proxyType), true, ""))
        }
    }

    private fun buildProxyType(
        type: String,
        user: String,
        pass: String,
        secret: String,
    ): TdApi.ProxyType? = when (type.lowercase()) {
        "socks5" -> TdApi.ProxyTypeSocks5(user, pass)
        "http" -> TdApi.ProxyTypeHttp(user, pass, false)
        "mtproto" -> if (secret.isNotBlank()) TdApi.ProxyTypeMtproto(secret) else null
        else -> null
    }

    // -------------------- Chats, Bot Media & Downloads --------------------

    fun listSavedFiles(chatMode: String = "bot"): List<Map<String, Any?>> {
        val c = client ?: return emptyList()
        if (authState != "ready") return emptyList()
        lastError = ""
        return runCatching {
            runBlocking(Dispatchers.IO) {
                withTimeout(15_000L) {
                    if (meChatId == 0L || meName.isBlank()) {
                        val me = c.send(TdApi.GetMe()) as? TdApi.User
                        if (me != null) {
                            val savedChat = runCatching {
                                c.send(TdApi.CreatePrivateChat(me.id, false)) as? TdApi.Chat
                            }.getOrNull()
                            meChatId = savedChat?.id ?: me.id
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
                        botChatId
                    }

                    if (targetId == 0L) {
                        if (chatMode != "saved") lastError = "BOT_CHAT_NOT_STARTED"
                        return@withTimeout emptyList()
                    }

                    runCatching { c.send(TdApi.OpenChat(targetId)) }
                    val history = runCatching {
                        c.send(TdApi.GetChatHistory(targetId, 0L, 0, 50, false)) as? TdApi.Messages
                    }.getOrElse { err ->
                        val msg = err.message.orEmpty()
                        if (msg.contains("Chat not found", ignoreCase = true) ||
                            msg.contains("PEER_ID_INVALID", ignoreCase = true)
                        ) {
                            lastError = if (chatMode == "saved") "Saved Messages خالی است" else "BOT_CHAT_NOT_STARTED"
                            return@withTimeout emptyList()
                        }
                        throw err
                    } ?: return@withTimeout emptyList()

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
                val f = c.send(TdApi.DownloadFile(fileId, 16, 0L, 0L, false)) as? TdApi.File
                if (f != null) handleFileUpdate(f)
            }
        }
        DownloadForegroundService.updateSource(
            context,
            "tg",
            1,
            requestedNames[fileId] ?: "Telegram file #$fileId",
            -1,
        )
        return true
    }

    fun cancelDownload(fileId: Int): Boolean {
        val c = client ?: return false
        scope.launch {
            runCatching { c.send(TdApi.CancelDownloadFile(fileId, false)) }
            fileStates.remove(fileId)
            syncForegroundService()
        }
        return true
    }

    fun deleteDownloadedFile(fileId: Int, localUri: String): Boolean {
        val c = client
        if (c != null && fileId > 0) {
            scope.launch {
                runCatching { c.send(TdApi.CancelDownloadFile(fileId, false)) }
                runCatching { c.send(TdApi.DeleteFile(fileId)) }
            }
        }
        val deletedFromStorage = if (localUri.isNotBlank()) {
            DownloadStorageHelper.deleteStoredFile(context, localUri)
        } else {
            true
        }
        fileStates.remove(fileId)
        exportedUris.remove(fileId)
        requestedNames.remove(fileId)
        syncForegroundService()
        return deletedFromStorage
    }

    private fun <T : TdApi.Object> runSend(
        timeoutMs: Long = 20_000L,
        block: () -> TdApi.Function<T>,
    ): String? {
        val c = client ?: return "ابتدا اتصال تلگرام را شروع کنید"
        return try {
            runBlocking(Dispatchers.IO) {
                withTimeout(timeoutMs) {
                    c.awaitInit()
                    c.send(block())
                }
            }
            null
        } catch (_: TimeoutCancellationException) {
            val friendly =
                "پاسخی از سرور تلگرام دریافت نشد. اگر بدون فیلترشکن هستید، VPN روشن کنید یا از بخش پروکسی استفاده کنید."
            lastError = friendly
            friendly
        } catch (t: Throwable) {
            val friendly = friendlyError(t.message)
            lastError = friendly
            friendly
        }
    }

    private fun friendlyError(raw: String?): String {
        val msg = raw ?: return "خطای نامشخص"
        return when {
            msg.contains("PHONE_NUMBER_INVALID", ignoreCase = true) ->
                "شماره موبایل نامعتبر است"
            msg.contains("PHONE_CODE_INVALID", ignoreCase = true) ->
                "کد وارد شده اشتباه است"
            msg.contains("PHONE_CODE_EXPIRED", ignoreCase = true) ->
                "کد منقضی شده است؛ دوباره ارسال کنید"
            msg.contains("PASSWORD_HASH_INVALID", ignoreCase = true) ->
                "رمز دو مرحله‌ای اشتباه است"
            msg.contains("FLOOD_WAIT", ignoreCase = true) ->
                "محدودیت موقت تلگرام (Flood Wait)؛ چند دقیقه صبر کنید"
            msg.contains("Timed out", ignoreCase = true) ->
                "زمان اتصال تمام شد؛ اینترنت یا پروکسی MTProto/SOCKS5 را بررسی کنید"
            else -> msg
        }
    }

    private fun handleConnectionState(state: TdApi.ConnectionState) {
        connectionState = when (state) {
            is TdApi.ConnectionStateReady -> "ready"
            is TdApi.ConnectionStateUpdating -> "updating"
            is TdApi.ConnectionStateConnectingToProxy -> "connecting_proxy"
            is TdApi.ConnectionStateConnecting -> "connecting"
            is TdApi.ConnectionStateWaitingForNetwork -> "waiting_network"
            else -> "connecting"
        }
    }

    private fun handleAuthState(state: TdApi.AuthorizationState) {
        authState = when (state) {
            is TdApi.AuthorizationStateWaitPhoneNumber -> {
                passwordHint = ""
                hasRecoveryEmail = false
                "wait_phone"
            }
            is TdApi.AuthorizationStateWaitCode -> {
                passwordHint = ""
                "wait_code"
            }
            is TdApi.AuthorizationStateWaitPassword -> {
                passwordHint = state.passwordHint.orEmpty()
                hasRecoveryEmail = state.hasRecoveryEmailAddress
                "wait_password"
            }
            is TdApi.AuthorizationStateReady -> {
                lastError = ""
                passwordHint = ""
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
            is TdApi.AuthorizationStateWaitTdlibParameters -> "wait_params"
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
                val uri = DownloadStorageHelper.exportFile(
                    context = context,
                    source = File(file.local.path),
                    fileName = name,
                    mime = DownloadStorageHelper.guessMime(name),
                )
                exportedUris[file.id] = uri
            }
        }
        syncForegroundService()
    }

    private fun syncForegroundService() {
        val active = fileStates.values.filter { it.local.isDownloadingActive }
        if (active.isEmpty()) {
            DownloadForegroundService.updateSource(context, "tg", 0)
            return
        }
        val first = active.first()
        val label = requestedNames[first.id] ?: "Telegram file #${first.id}"
        val expected = first.expectedSize.coerceAtLeast(first.size).coerceAtLeast(0L)
        val pct = if (expected > 0L) {
            ((first.local.downloadedSize * 100L) / expected).toInt().coerceIn(0, 100)
        } else {
            -1
        }
        DownloadForegroundService.updateSource(context, "tg", active.size, label, pct)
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
            is TdApi.MessageVoiceNote -> Triple(
                content.voiceNote.voice,
                "voice_${msg.id}.ogg",
                "audio",
            )
            else -> return null
        }

        val liveFile = fileStates[file.id] ?: file
        val cleanName = requestedNames[liveFile.id] ?: sanitizeFileName(name)
        val expected = liveFile.expectedSize.coerceAtLeast(liveFile.size).coerceAtLeast(0L)
        return mapOf(
            "messageId" to msg.id,
            "fileId" to liveFile.id,
            "name" to cleanName,
            "kind" to kind,
            "category" to DownloadStorageHelper.autoCategory(cleanName),
            "sizeBytes" to expected,
            "downloadedBytes" to liveFile.local.downloadedSize,
            "isDownloading" to liveFile.local.isDownloadingActive,
            "isCompleted" to liveFile.local.isDownloadingCompleted,
            "localPath" to liveFile.local.path,
            "localUri" to (exportedUris[liveFile.id] ?: ""),
            "dateSec" to msg.date.toLong(),
        )
    }

    private fun normalizeDigits(raw: String): String = raw.map { ch ->
        when (ch) {
            in '۰'..'۹' -> ('0'.code + (ch.code - '۰'.code)).toChar()
            in '٠'..'٩' -> ('0'.code + (ch.code - '٠'.code)).toChar()
            else -> ch
        }
    }.joinToString("")

    private fun sanitizeFileName(raw: String): String =
        raw.map { ch ->
            if (ch.code < 0x20 || ch in "\\/:*?\"<>|") '_' else ch
        }.joinToString("").trim().trim('.').ifBlank { "telegram_file" }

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
        private const val KEY_PROXIES_JSON = "proxies_json"
        private const val BOT_USERNAME = "Omnixapp_bot"
    }
}
