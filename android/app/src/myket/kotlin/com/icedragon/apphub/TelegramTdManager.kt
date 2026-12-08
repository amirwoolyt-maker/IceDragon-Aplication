package com.icedragon.apphub

import android.content.Context

/**
 * Store-compliant stub for Myket Edition (all Telegram & Proxy features excluded).
 */
class TelegramTdManager(private val context: Context) {
    fun getState(): Map<String, Any?> = mapOf(
        "authState" to "disabled",
        "connectionState" to "disabled",
        "error" to "",
        "passwordHint" to "",
        "hasRecoveryEmail" to false,
        "meName" to "",
        "hasCredentials" to false,
        "apiId" to 0,
        "hasProxy" to false,
        "proxyServer" to "",
        "proxyPort" to 0,
        "proxyType" to "",
        "proxyCount" to 0,
    )

    fun start(rawApiId: Int, rawApiHash: String): Map<String, Any?> = getState()
    fun sendPhone(phone: String): String? = null
    fun sendCode(code: String): String? = null
    fun resendCode(): String? = null
    fun sendPassword(password: String): String? = null
    fun resetAuth(): Boolean = true
    fun logout(): Boolean = true
    fun listProxies(): List<Map<String, Any?>> = emptyList()
    fun addProxyLinksBatch(rawText: String, autoEnableFirst: Boolean = true): List<Map<String, Any?>> = emptyList()
    fun setProxy(type: String, server: String, port: Int, user: String = "", pass: String = "", secret: String = ""): String? = null
    fun activateProxyById(id: String): Boolean = false
    fun removeProxyById(id: String): Boolean = false
    fun testAndSelectBestProxy(): Map<String, Any?> = emptyMap()
    fun getSavedProxyChannel(): String = ""
    fun fetchProxiesFromChannel(rawChannel: String): Map<String, Any?> = emptyMap()
    fun listSavedFiles(chatMode: String = "bot"): List<Map<String, Any?>> = emptyList()
    fun reorderFiles(orderedFileIds: List<Int>): Boolean = false
    fun ensureReadyForBackground(timeoutMs: Long = 18_000L): Boolean = false
    fun triggerScheduledFileStart(fileId: Int, fileName: String): Boolean = false
    fun triggerGlobalScheduledStart(orderedFiles: List<Pair<Int, String>>): Int = 0
    fun pauseAllTg(): Int = 0
    fun downloadFile(fileId: Int, fileName: String, forceBypassLimit: Boolean = false): Boolean = false
    fun cancelDownload(fileId: Int): Boolean = false
    fun deleteDownloadedFile(fileId: Int, localUri: String): Boolean = false

    companion object {
        @Volatile
        private var instance: TelegramTdManager? = null

        fun getInstance(context: Context): TelegramTdManager =
            instance ?: synchronized(this) {
                instance ?: TelegramTdManager(context.applicationContext).also { instance = it }
            }
    }
}
