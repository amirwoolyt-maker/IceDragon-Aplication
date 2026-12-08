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
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URL
import java.net.URLDecoder
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * Direct Telegram MTProto client using TDLib (no 20 MB / 50 MB Bot API cap).
 * - Resolves stored/BuildConfig credentials safely even if start() is triggered with empty hash.
 * - Runs tdClient.updates collection independently so proxy checks never stall auth/download events.
 * - Explicitly disables TDLib internal proxies in VPN / direct mode so dead proxies never linger.
 * - Tests proxies via real TDLib PingProxy before auto-selecting, rather than fake TCP port checks.
 * - Starts file downloads synchronously with priority = 32 + foreground service wake lock.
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

    @Volatile
    private var lastAutoFailoverMs: Long = 0L

    private val fileStates = ConcurrentHashMap<Int, TdApi.File>()
    private val exportedUris = ConcurrentHashMap<Int, String>()
    private val requestedNames = ConcurrentHashMap<Int, String>()
    private val activeDownloadIds = ConcurrentHashMap.newKeySet<Int>()
    private val queuedDownloadIds = ArrayDeque<Int>()
    private val tgQueueLock = Any()
    private val exportLock = Any()
    private val speedSamples = ConcurrentHashMap<Int, Pair<Long, Long>>()
    private val fileSpeedsBps = ConcurrentHashMap<Int, Long>()
    private val fileOrderMap = ConcurrentHashMap<Int, Int>()

    init {
        loadExportedUris()
        loadFileOrder()
    }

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
        val verified: Boolean = false,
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
            "verified" to verified,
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
            put("verified", verified)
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
            "proxyCount" to loadProxyProfiles().size,
        )
    }

    @Synchronized
    fun start(rawApiId: Int, rawApiHash: String): Map<String, Any?> {
        val (fallbackId, fallbackHash) = resolveCredentials()
        val apiId = if (rawApiId > 0) rawApiId else fallbackId
        val apiHash = rawApiHash.trim().ifBlank { fallbackHash }
        if (apiId <= 0 || apiHash.isBlank()) {
            lastError = "Invalid API ID or API Hash"
            return getState()
        }
        prefs.edit()
            .putInt(KEY_API_ID, apiId)
            .putString(KEY_API_HASH, apiHash)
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
                apiHash = apiHash,
            )
            client = tdClient
            tdClient.init()

            // Collect TDLib updates immediately without blocking on proxy setup.
            scope.launch {
                tdClient.updates.collect { update ->
                    when (update) {
                        is TdApi.UpdateAuthorizationState -> handleAuthState(update.authorizationState)
                        is TdApi.UpdateConnectionState -> handleConnectionState(update.state)
                        is TdApi.UpdateFile -> handleFileUpdate(update.file)
                    }
                }
            }

            // Apply saved proxy OR explicitly disable stale internal proxies for VPN mode.
            scope.launch {
                applyOrClearSavedProxy(tdClient)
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
        activeDownloadIds.clear()
        synchronized(tgQueueLock) { queuedDownloadIds.clear() }
        speedSamples.clear()
        fileSpeedsBps.clear()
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

    fun addProxyLinksBatch(rawText: String, autoEnableFirst: Boolean = true): List<Map<String, Any?>> {
        val tokens = rawText
            .split(Regex("\\s+"))
            .map { it.trim().trim('"', '\'', ',', ';', ')', '(', '\u200c', '\u200f') }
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
            return disableAllTdProxies(c)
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
            client?.let { disableAllTdProxies(it) }
        }
        return true
    }

    private fun disableAllTdProxies(tdClient: TdClient): String? = runCatching {
        runBlocking(Dispatchers.IO) {
            withTimeout(8_000L) {
                tdClient.awaitInit()
                tdClient.send(TdApi.DisableProxy())
                val proxies = runCatching { tdClient.send(TdApi.GetProxies()) as? TdApi.AddedProxies }.getOrNull()
                proxies?.proxies?.forEach { added ->
                    runCatching { tdClient.send(TdApi.RemoveProxy(added.id)) }
                }
            }
        }
        null
    }.getOrElse { it.message }

    /**
     * Tests proxies using real TDLib PingProxy (actually reaches Telegram DCs).
     * Never auto-enables an unverified MTProto/SOCKS proxy just because raw TCP port opened.
     */
    fun testAndSelectBestProxy(): Map<String, Any?> {
        val list = loadProxyProfiles()
        if (list.isEmpty()) {
            return mapOf("proxies" to emptyList<Any>(), "bestId" to "", "bestPingMs" to -1L)
        }

        val c = client
        if (c != null) {
            runCatching { runBlocking(Dispatchers.IO) { withTimeout(5_000L) { c.awaitInit() } } }
        }

        val measured = runBlocking(Dispatchers.IO) {
            list.map { p ->
                async { measureProxyPing(c, p) }
            }.awaitAll()
        }

        // Only auto-activate proxies that verified end-to-end against Telegram DCs via TDLib.
        val bestVerified = measured.filter { it.verified && it.pingMs > 0L }.minByOrNull { it.pingMs }
        val finalList = if (bestVerified != null) {
            measured.map { it.copy(enabled = it.id == bestVerified.id) }
        } else {
            measured
        }
        saveProxyProfiles(finalList)

        if (bestVerified != null) {
            saveLegacyProxy(bestVerified)
            if (c != null) {
                val pType = buildProxyType(bestVerified.type, bestVerified.user, bestVerified.pass, bestVerified.secret)
                if (pType != null) {
                    runCatching {
                        runBlocking(Dispatchers.IO) {
                            withTimeout(8_000L) {
                                c.send(TdApi.AddProxy(TdApi.Proxy(bestVerified.server, bestVerified.port, pType), true, ""))
                            }
                        }
                    }
                }
            }
        }

        return mapOf(
            "proxies" to finalList.sortedWith(
                compareByDescending<ProxyProfile> { it.verified }
                    .thenBy { if (it.pingMs > 0L) it.pingMs else Long.MAX_VALUE },
            ).map { it.toMap() },
            "bestId" to (bestVerified?.id ?: ""),
            "bestPingMs" to (bestVerified?.pingMs ?: -1L),
        )
    }

    fun getSavedProxyChannel(): String =
        prefs.getString(KEY_PROXY_CHANNEL, "") ?: ""

    /**
     * Fetches proxy links from a public Telegram channel (via TDLib when logged in,
     * and via https://t.me/s/<channel> as fallback), tests them on the current network,
     * prunes dead channel proxies, and activates the fastest verified proxy.
     */
    fun fetchProxiesFromChannel(rawChannel: String): Map<String, Any?> {
        val username = normalizeChannelUsername(rawChannel)
        if (username.isBlank()) {
            return mapOf(
                "error" to "نام کانال پروکسی نامعتبر است (مثال: @ProxyMTProto)",
                "channel" to rawChannel.trim(),
                "fetchedCount" to 0,
                "proxies" to listProxies(),
                "bestId" to "",
                "bestPingMs" to -1L,
            )
        }
        prefs.edit().putString(KEY_PROXY_CHANNEL, username).apply()

        val foundLinks = LinkedHashSet<String>()
        val c = client
        var tdTried = false
        var httpTriedOk = false
        if (c != null && authState == "ready") {
            tdTried = true
            runCatching {
                runBlocking(Dispatchers.IO) {
                    withTimeout(15_000L) {
                        val chat = c.send(TdApi.SearchPublicChat(username)) as? TdApi.Chat
                        if (chat != null) {
                            runCatching { c.send(TdApi.OpenChat(chat.id)) }
                            var fromId = 0L
                            var attempts = 0
                            var totalMsgs = 0
                            while (attempts < 4 && totalMsgs < 50 && foundLinks.size < 25) {
                                attempts++
                                val history = c.send(
                                    TdApi.GetChatHistory(chat.id, fromId, 0, 30, false),
                                ) as? TdApi.Messages ?: break
                                val msgs = history.messages
                                if (msgs.isEmpty()) {
                                    kotlinx.coroutines.delay(350L)
                                    continue
                                }
                                totalMsgs += msgs.size
                                msgs.forEach { msg ->
                                    scanTdMessageForProxies(msg, foundLinks)
                                }
                                fromId = msgs.last().id
                                if (msgs.size <= 2 && attempts == 1) {
                                    kotlinx.coroutines.delay(400L)
                                }
                            }
                        }
                    }
                }
            }
        }

        if (foundLinks.size < 10) {
            runCatching {
                val conn = (URL("https://t.me/s/$username").openConnection() as HttpURLConnection).apply {
                    connectTimeout = 10_000
                    readTimeout = 10_000
                    instanceFollowRedirects = true
                    setRequestProperty(
                        "User-Agent",
                        "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/124.0.0.0 Mobile Safari/537.36",
                    )
                    setRequestProperty("Accept-Language", "en-US,en;q=0.9")
                }
                val code = conn.responseCode
                if (code in 200..299) {
                    httpTriedOk = true
                    val rawBody = conn.inputStream.bufferedReader().use { it.readText() }
                    val decoded = rawBody
                        .replace("&amp;", "&")
                        .replace("&#38;", "&")
                        .replace("\\u0026", "&")
                        .replace("&quot;", "\"")
                    extractProxyLinksFromText(decoded, foundLinks)
                }
                conn.disconnect()
            }
        }

        val candidates = foundLinks.take(25)
        if (candidates.isEmpty()) {
            val hintMsg = when {
                !tdTried && !httpTriedOk ->
                    "دسترسی به t.me/s/$username بدون VPN مسدود است یا اینترنت قطع است. یک‌بار با VPN تست کنید یا ابتدا وارد تلگرام شوید."
                else ->
                    "پروکسی‌ای در پیام‌های اخیر کانال @$username پیدا نشد. کانال دیگری (مثل @ProxyMTProto) را امتحان کنید."
            }
            return mapOf(
                "error" to hintMsg,
                "channel" to username,
                "fetchedCount" to 0,
                "proxies" to listProxies(),
                "bestId" to "",
                "bestPingMs" to -1L,
            )
        }

        val existingKeys = loadProxyProfiles().map {
            "${it.server.lowercase()}:${it.port}:${it.type}"
        }.toSet()

        addProxyLinksBatch(candidates.joinToString("\n"), autoEnableFirst = false)

        val newlyAddedIds = loadProxyProfiles()
            .filter { "${it.server.lowercase()}:${it.port}:${it.type}" !in existingKeys }
            .map { it.id }
            .toSet()

        val testResult = testAndSelectBestProxy()

        // Remove dead newly-fetched channel proxies so the list stays clean.
        if (newlyAddedIds.isNotEmpty()) {
            val cleaned = loadProxyProfiles().filterNot {
                it.id in newlyAddedIds && !it.verified && !it.enabled
            }
            saveProxyProfiles(cleaned)
        }

        val finalProxies = loadProxyProfiles().sortedWith(
            compareByDescending<ProxyProfile> { it.verified }
                .thenBy { if (it.pingMs > 0L) it.pingMs else Long.MAX_VALUE },
        ).map { it.toMap() }

        return mapOf(
            "error" to null,
            "channel" to username,
            "fetchedCount" to candidates.size,
            "proxies" to finalProxies,
            "bestId" to (testResult["bestId"] ?: ""),
            "bestPingMs" to (testResult["bestPingMs"] ?: -1L),
        )
    }

    private fun normalizeChannelUsername(raw: String): String {
        var s = raw.trim()
        s = s.removePrefix("https://").removePrefix("http://")
        s = s.removePrefix("t.me/s/").removePrefix("t.me/")
        s = s.removePrefix("telegram.me/s/").removePrefix("telegram.me/")
        s = s.trimStart('@')
        s = s.substringBefore('/').substringBefore('?').substringBefore('#')
        return s.filter { it.isLetterOrDigit() || it == '_' }
    }

    private fun scanTdMessageForProxies(msg: TdApi.Message, out: MutableSet<String>) {
        val formatted: TdApi.FormattedText? = when (val content = msg.content) {
            is TdApi.MessageText -> content.text
            is TdApi.MessagePhoto -> content.caption
            is TdApi.MessageVideo -> content.caption
            is TdApi.MessageDocument -> content.caption
            is TdApi.MessageAnimation -> content.caption
            else -> null
        }
        if (formatted != null) {
            extractProxyLinksFromText(formatted.text, out)
            formatted.entities?.forEach { entity ->
                val urlEntity = entity.type as? TdApi.TextEntityTypeTextUrl
                if (urlEntity != null) {
                    extractProxyLinksFromText(urlEntity.url, out)
                }
            }
        }
        val kb = msg.replyMarkup as? TdApi.ReplyMarkupInlineKeyboard
        kb?.rows?.forEach { row ->
            row.forEach { btn ->
                val urlBtn = btn.type as? TdApi.InlineKeyboardButtonTypeUrl
                if (urlBtn != null) {
                    extractProxyLinksFromText(urlBtn.url, out)
                }
            }
        }
    }

    private fun extractProxyLinksFromText(raw: String, out: MutableSet<String>) {
        if (raw.isBlank()) return
        val regex = Regex(
            """(?:https?://)?(?:t\.me|telegram\.me)/(?:proxy|socks)\?[^\s"'<>()]+|tg:(?://)?(?:proxy|socks)\?[^\s"'<>()]+|(?:socks5?|https?)://[^\s"'<>()]+""",
            RegexOption.IGNORE_CASE,
        )
        regex.findAll(raw).forEach { match ->
            val link = match.value.trimEnd('.', ',', ';', ')', ']')
            if (parseProxyLink(link) != null) {
                out.add(link)
            }
        }
    }

    private suspend fun measureProxyPing(tdClient: TdClient?, p: ProxyProfile): ProxyProfile {
        if (tdClient != null) {
            val pType = buildProxyType(p.type, p.user, p.pass, p.secret)
            if (pType != null) {
                val tdPing = runCatching {
                    withTimeoutOrNull(8_500L) {
                        val res = tdClient.send(TdApi.PingProxy(TdApi.Proxy(p.server, p.port, pType)))
                        if (res is TdApi.Seconds) (res.seconds * 1000.0).toLong().coerceAtLeast(1L) else -1L
                    }
                }.getOrNull()
                if (tdPing != null && tdPing > 0L) {
                    return p.copy(pingMs = tdPing, verified = true)
                }
            }
            return p.copy(pingMs = -1L, verified = false)
        }

        val tcpMs = runCatching {
            val startNs = System.nanoTime()
            Socket().use { sock -> sock.connect(InetSocketAddress(p.server, p.port), 3_500) }
            ((System.nanoTime() - startNs) / 1_000_000L).coerceAtLeast(1L)
        }.getOrDefault(-1L)
        return p.copy(pingMs = tcpMs, verified = false)
    }

    private fun parseProxyLink(raw: String): ProxyProfile? {
        val text = raw.trim()
        if (text.isBlank()) return null

        if (text.contains("server=", ignoreCase = true) && text.contains("port=", ignoreCase = true)) {
            val normalizedUri = when {
                text.startsWith("t.me/", ignoreCase = true) ||
                    text.startsWith("telegram.me/", ignoreCase = true) -> "https://$text"
                text.startsWith("tg:proxy", ignoreCase = true) ->
                    "tg://proxy${text.substring(8)}"
                text.startsWith("tg:socks", ignoreCase = true) ->
                    "tg://socks${text.substring(8)}"
                else -> text
            }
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
                        verified = o.optBoolean("verified", false),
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

    private suspend fun applyOrClearSavedProxy(tdClient: TdClient) {
        val server = prefs.getString(KEY_PROXY_SERVER, "").orEmpty()
        val port = prefs.getInt(KEY_PROXY_PORT, 0)
        val type = prefs.getString(KEY_PROXY_TYPE, "").orEmpty()
        runCatching { tdClient.awaitInit() }
        if (server.isBlank() || port <= 0 || type.isBlank()) {
            // Explicitly disable & remove any leftover proxies inside TDLib's SQLite DB so VPN works cleanly.
            runCatching {
                tdClient.send(TdApi.DisableProxy())
                val proxies = runCatching { tdClient.send(TdApi.GetProxies()) as? TdApi.AddedProxies }.getOrNull()
                proxies?.proxies?.forEach { runCatching { tdClient.send(TdApi.RemoveProxy(it.id)) } }
            }
            return
        }
        val user = prefs.getString(KEY_PROXY_USER, "").orEmpty()
        val pass = prefs.getString(KEY_PROXY_PASS, "").orEmpty()
        val secret = prefs.getString(KEY_PROXY_SECRET, "").orEmpty()
        val proxyType = buildProxyType(type, user, pass, secret) ?: return
        runCatching {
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
                    val allMsgs = mutableListOf<TdApi.Message>()
                    var fromId = 0L
                    var page = 0
                    while (page < 4 && allMsgs.size < 200) {
                        page++
                        val history = runCatching {
                            c.send(TdApi.GetChatHistory(targetId, fromId, 0, 50, false)) as? TdApi.Messages
                        }.getOrElse { err ->
                            val msg = err.message.orEmpty()
                            if (msg.contains("Chat not found", ignoreCase = true) ||
                                msg.contains("PEER_ID_INVALID", ignoreCase = true)
                            ) {
                                lastError = if (chatMode == "saved") "Saved Messages خالی است" else "BOT_CHAT_NOT_STARTED"
                                return@withTimeout emptyList()
                            }
                            throw err
                        } ?: break
                        if (history.messages.isEmpty()) break
                        allMsgs.addAll(history.messages)
                        fromId = history.messages.last().id
                    }

                    val extracted = allMsgs.mapNotNull { msg -> extractMediaItem(msg) }
                    extracted.withIndex()
                        .sortedWith(
                            compareBy<IndexedValue<Map<String, Any?>>> {
                                val fid = (it.value["fileId"] as? Int) ?: 0
                                fileOrderMap[fid] ?: (1_000_000 + it.index)
                            }.thenBy { it.index },
                        )
                        .map { it.value }
                }
            }
        }.getOrElse {
            lastError = it.message ?: "خطا در دریافت لیست فایل‌های تلگرام"
            emptyList()
        }
    }

    fun reorderFiles(orderedFileIds: List<Int>): Boolean {
        if (orderedFileIds.isEmpty()) return false
        orderedFileIds.forEachIndexed { idx, fid ->
            if (fid > 0) fileOrderMap[fid] = idx
        }
        synchronized(tgQueueLock) {
            val sorted = queuedDownloadIds.sortedBy { fileOrderMap[it] ?: Int.MAX_VALUE }
            queuedDownloadIds.clear()
            queuedDownloadIds.addAll(sorted)
        }
        saveFileOrder()
        return true
    }

    fun ensureReadyForBackground(timeoutMs: Long = 18_000L): Boolean {
        if (client != null && authState == "ready") return true
        if (client == null || authState == "uninitialized" || authState == "closed" || authState == "error") {
            start(0, "")
        }
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            if (client != null && authState == "ready") return true
            runCatching { Thread.sleep(250L) }
        }
        return client != null && authState == "ready"
    }

    fun triggerScheduledFileStart(fileId: Int, fileName: String): Boolean {
        if (!ensureReadyForBackground()) return false
        return downloadFile(fileId, fileName, forceBypassLimit = true)
    }

    fun triggerGlobalScheduledStart(orderedFiles: List<Pair<Int, String>>): Int {
        if (!ensureReadyForBackground()) return 0
        val targets = if (orderedFiles.isNotEmpty()) {
            orderedFiles
        } else {
            (listSavedFiles("bot") + listSavedFiles("saved"))
                .filter { it["isCompleted"] != true }
                .mapNotNull {
                    val fid = (it["fileId"] as? Number)?.toInt() ?: 0
                    if (fid > 0) fid to (it["name"]?.toString() ?: "") else null
                }
        }
        var count = 0
        for ((fid, fname) in targets) {
            val existing = fileStates[fid]
            if (existing?.local?.isDownloadingCompleted == true) continue
            if (downloadFile(fid, fname, forceBypassLimit = false)) count++
        }
        return count
    }

    fun pauseAllTg(): Int {
        val c = client ?: return 0
        val toCancel = mutableListOf<Int>()
        synchronized(tgQueueLock) {
            toCancel.addAll(activeDownloadIds)
            toCancel.addAll(queuedDownloadIds)
            activeDownloadIds.clear()
            queuedDownloadIds.clear()
        }
        for (fid in toCancel) {
            fileSpeedsBps.remove(fid)
            speedSamples.remove(fid)
        }
        if (toCancel.isNotEmpty()) {
            scope.launch {
                for (fid in toCancel) {
                    runCatching { c.send(TdApi.CancelDownloadFile(fid, false)) }
                }
                syncForegroundService()
            }
        } else {
            syncForegroundService()
        }
        return toCancel.size
    }

    fun downloadFile(
        fileId: Int,
        fileName: String,
        forceBypassLimit: Boolean = false,
    ): Boolean {
        val c = client ?: return false
        if (fileId <= 0) return false
        val currentState = fileStates[fileId]
        var cleanCustom = if (fileName.isNotBlank()) sanitizeFileName(fileName) else ""
        if (cleanCustom.isNotBlank() && !cleanCustom.contains('.')) {
            val origName = currentState?.local?.path?.let { File(it).name }.orEmpty()
            val origExt = origName.substringAfterLast('.', "")
            if (origExt.isNotBlank()) cleanCustom = "$cleanCustom.$origExt"
        }
        if (cleanCustom.isNotBlank()) {
            requestedNames[fileId] = cleanCustom
        }
        exportedUris.remove(fileId)

        val shouldStartNow: Boolean
        synchronized(tgQueueLock) {
            if (activeDownloadIds.contains(fileId)) return true
            if (forceBypassLimit || activeDownloadIds.size < MAX_CONCURRENT_TG) {
                activeDownloadIds.add(fileId)
                queuedDownloadIds.remove(fileId)
                shouldStartNow = true
            } else {
                if (!queuedDownloadIds.contains(fileId)) {
                    queuedDownloadIds.addLast(fileId)
                }
                val sorted = queuedDownloadIds.sortedBy { fileOrderMap[it] ?: Int.MAX_VALUE }
                queuedDownloadIds.clear()
                queuedDownloadIds.addAll(sorted)
                shouldStartNow = false
            }
        }
        if (!shouldStartNow) {
            syncForegroundService()
            return true
        }
        return startTdDownloadNow(c, fileId)
    }

    private fun startTdDownloadNow(c: TdClient, fileId: Int): Boolean {
        // Start TDLib DownloadFile immediately at priority = 32 so up to 3 files run concurrently.
        val started = runCatching {
            runBlocking(Dispatchers.IO) {
                withTimeout(4_000L) {
                    val f = c.send(TdApi.DownloadFile(fileId, 32, 0L, 0L, false)) as? TdApi.File
                    if (f != null) handleFileUpdate(f)
                    true
                }
            }
        }.getOrElse {
            scope.launch {
                runCatching {
                    val f = c.send(TdApi.DownloadFile(fileId, 32, 0L, 0L, false)) as? TdApi.File
                    if (f != null) handleFileUpdate(f)
                }.onFailure { err ->
                    activeDownloadIds.remove(fileId)
                    fileSpeedsBps.remove(fileId)
                    lastError = err.message ?: "دانلود تلگرام ناموفق بود"
                    dispatchNextTgDownload()
                }
            }
            true
        }

        DownloadForegroundService.updateSource(
            context,
            "tg",
            activeDownloadIds.size.coerceAtLeast(1),
            requestedNames[fileId] ?: "Telegram file #$fileId",
            -1,
        )
        return started
    }

    private fun dispatchNextTgDownload() {
        val c = client ?: return
        val nextIds = mutableListOf<Int>()
        synchronized(tgQueueLock) {
            while (activeDownloadIds.size < MAX_CONCURRENT_TG && queuedDownloadIds.isNotEmpty()) {
                val nextId = queuedDownloadIds.removeFirst()
                if (activeDownloadIds.add(nextId)) {
                    nextIds.add(nextId)
                }
            }
        }
        for (id in nextIds) {
            scope.launch { startTdDownloadNow(c, id) }
        }
    }

    fun cancelDownload(fileId: Int): Boolean {
        val c = client ?: return false
        activeDownloadIds.remove(fileId)
        synchronized(tgQueueLock) { queuedDownloadIds.remove(fileId) }
        fileSpeedsBps.remove(fileId)
        speedSamples.remove(fileId)
        scope.launch {
            runCatching { c.send(TdApi.CancelDownloadFile(fileId, false)) }
            dispatchNextTgDownload()
            syncForegroundService()
        }
        return true
    }

    fun deleteDownloadedFile(fileId: Int, localUri: String): Boolean {
        val c = client
        activeDownloadIds.remove(fileId)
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
                "زمان اتصال تمام شد؛ اینترنت، VPN یا پروکسی را بررسی کنید"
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
        if (connectionState == "connecting_proxy") {
            val now = System.currentTimeMillis()
            if (now - lastAutoFailoverMs > 45_000L && loadProxyProfiles().size > 1) {
                lastAutoFailoverMs = now
                scope.launch {
                    kotlinx.coroutines.delay(12_000L)
                    if (connectionState == "connecting_proxy" || connectionState == "waiting_network") {
                        runCatching { testAndSelectBestProxy() }
                    }
                }
            }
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
                            val savedChat = runCatching {
                                client?.send(TdApi.CreatePrivateChat(me.id, false)) as? TdApi.Chat
                            }.getOrNull()
                            meChatId = savedChat?.id ?: me.id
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
        val nowMs = System.currentTimeMillis()
        val done = file.local.downloadedSize
        if (file.local.isDownloadingCompleted && file.local.path.isNotBlank()) {
            activeDownloadIds.remove(file.id)
            fileSpeedsBps.remove(file.id)
            speedSamples.remove(file.id)
            DownloadScheduleManager.clearTgItemSchedule(context, file.id)
            synchronized(exportLock) {
                if (!exportedUris.containsKey(file.id)) {
                    val name = requestedNames[file.id] ?: File(file.local.path).name
                    runCatching {
                        val uri = DownloadStorageHelper.exportFile(
                            context = context,
                            source = File(file.local.path),
                            fileName = name,
                            mime = DownloadStorageHelper.guessMime(name),
                        )
                        exportedUris[file.id] = uri
                        saveExportedUris()
                    }
                }
            }
            dispatchNextTgDownload()
        } else if (file.local.isDownloadingActive) {
            activeDownloadIds.add(file.id)
            val prev = speedSamples[file.id]
            if (prev == null) {
                speedSamples[file.id] = done to nowMs
            } else {
                val dtMs = nowMs - prev.second
                if (dtMs >= 450L) {
                    val delta = (done - prev.first).coerceAtLeast(0L)
                    val instantBps = (delta * 1000L) / dtMs
                    val oldSpeed = fileSpeedsBps[file.id] ?: instantBps
                    val smoothed = if (oldSpeed > 0L && instantBps > 0L) {
                        ((oldSpeed * 4L) + (instantBps * 6L)) / 10L
                    } else {
                        instantBps
                    }
                    fileSpeedsBps[file.id] = smoothed
                    speedSamples[file.id] = done to nowMs
                }
            }
        }
        syncForegroundService()
    }

    private fun syncForegroundService() {
        val active = fileStates.values.filter { it.local.isDownloadingActive }
        if (active.isEmpty() && activeDownloadIds.isEmpty()) {
            DownloadForegroundService.updateSource(context, "tg", 0)
            return
        }
        val first = active.firstOrNull()
        val label = if (first != null) {
            requestedNames[first.id] ?: "Telegram file #${first.id}"
        } else {
            val id = activeDownloadIds.firstOrNull() ?: 0
            requestedNames[id] ?: "Telegram download"
        }
        val expected = first?.expectedSize?.coerceAtLeast(first.size)?.coerceAtLeast(0L) ?: 0L
        val pct = if (first != null && expected > 0L) {
            ((first.local.downloadedSize * 100L) / expected).toInt().coerceIn(0, 100)
        } else {
            -1
        }
        val count = maxOf(active.size, activeDownloadIds.size)
        DownloadForegroundService.updateSource(context, "tg", count, label, pct)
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
            is TdApi.MessagePhoto -> {
                val largest = content.photo.sizes.lastOrNull()?.photo ?: return null
                Triple(largest, "photo_${msg.id}.jpg", "photo")
            }
            else -> return null
        }

        val liveFile = fileStates[file.id] ?: file
        val cleanName = requestedNames[liveFile.id] ?: sanitizeFileName(name)
        val expected = liveFile.expectedSize.coerceAtLeast(liveFile.size).coerceAtLeast(0L)
        val isDownloadingNow = liveFile.local.isDownloadingActive ||
            (activeDownloadIds.contains(liveFile.id) && !liveFile.local.isDownloadingCompleted)
        val isQueuedNow = !isDownloadingNow && !liveFile.local.isDownloadingCompleted &&
            synchronized(tgQueueLock) { queuedDownloadIds.contains(liveFile.id) }
        val (schedStartMs, schedStopMs) = DownloadScheduleManager.getTgItemSchedule(context, liveFile.id)
        return mapOf(
            "messageId" to msg.id,
            "fileId" to liveFile.id,
            "name" to cleanName,
            "kind" to kind,
            "category" to DownloadStorageHelper.autoCategory(cleanName),
            "sizeBytes" to expected,
            "downloadedBytes" to liveFile.local.downloadedSize,
            "speedBps" to (if (isDownloadingNow) (fileSpeedsBps[liveFile.id] ?: 0L) else 0L),
            "isDownloading" to isDownloadingNow,
            "isQueued" to isQueuedNow,
            "isCompleted" to liveFile.local.isDownloadingCompleted,
            "localPath" to liveFile.local.path,
            "localUri" to (exportedUris[liveFile.id] ?: ""),
            "dateSec" to msg.date.toLong(),
            "scheduledStartMs" to schedStartMs,
            "scheduledStopMs" to schedStopMs,
            "sortOrder" to (fileOrderMap[liveFile.id] ?: Int.MAX_VALUE),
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

    private fun loadExportedUris() {
        val raw = prefs.getString(KEY_EXPORTED_URIS_JSON, null) ?: return
        val obj = runCatching { JSONObject(raw) }.getOrNull() ?: return
        obj.keys().forEach { k ->
            val id = k.toIntOrNull()
            val v = obj.optString(k)
            if (id != null && v.isNotBlank()) {
                exportedUris[id] = v
            }
        }
    }

    private fun saveExportedUris() {
        val obj = JSONObject()
        exportedUris.forEach { (k, v) ->
            if (v.isNotBlank()) obj.put(k.toString(), v)
        }
        prefs.edit().putString(KEY_EXPORTED_URIS_JSON, obj.toString()).apply()
    }

    private fun loadFileOrder() {
        val raw = prefs.getString(KEY_FILE_ORDER_JSON, null) ?: return
        val obj = runCatching { JSONObject(raw) }.getOrNull() ?: return
        obj.keys().forEach { k ->
            val id = k.toIntOrNull()
            if (id != null) {
                fileOrderMap[id] = obj.optInt(k, Int.MAX_VALUE)
            }
        }
    }

    private fun saveFileOrder() {
        val obj = JSONObject()
        fileOrderMap.forEach { (k, v) -> obj.put(k.toString(), v) }
        prefs.edit().putString(KEY_FILE_ORDER_JSON, obj.toString()).apply()
    }

    companion object {
        @Volatile
        private var instance: TelegramTdManager? = null

        fun getInstance(context: Context): TelegramTdManager =
            instance ?: synchronized(this) {
                instance ?: TelegramTdManager(context.applicationContext).also { instance = it }
            }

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
        private const val KEY_PROXY_CHANNEL = "proxy_channel"
        private const val KEY_EXPORTED_URIS_JSON = "exported_uris_json"
        private const val KEY_FILE_ORDER_JSON = "file_order_json"
        private const val BOT_USERNAME = "Omnixapp_bot"
        private const val MAX_CONCURRENT_TG = 3
    }
}
