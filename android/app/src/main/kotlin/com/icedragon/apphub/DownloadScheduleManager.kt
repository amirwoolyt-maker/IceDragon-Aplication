package com.icedragon.apphub

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import android.net.Uri
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/**
 * Persistent native download scheduler for both HTTP Download Manager and Telegram Downloader.
 * - Supports Global Timers (3-by-3 in priority order) & Per-File Timers (force-starts even if >=3 active).
 * - Supports Auto-Stop / Pause time (e.g. 5 AM to 7 AM nightly internet) without deleting partial files.
 * - Survives app close and device reboot via AlarmManager + DownloadAlarmReceiver + ForegroundService.
 */
object DownloadScheduleManager {
    private const val PREFS_NAME = "omnix_download_schedules"
    private const val KEY_STATE_JSON = "schedules_v1"
    private const val ALARM_REQ_CODE = 42099

    private val lock = Any()
    private val inMemoryTimer = Executors.newSingleThreadScheduledExecutor()
    @Volatile
    private var pendingInMemoryFuture: ScheduledFuture<*>? = null

    data class HttpAction(val taskId: Long?, val isStart: Boolean)
    data class TgItemAction(val fileId: Int, val fileName: String, val isStart: Boolean)
    data class TgGlobalAction(val files: List<Pair<Int, String>>, val isStart: Boolean)

    fun canScheduleExactAlarms(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        val am = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return false
        return am.canScheduleExactAlarms()
    }

    fun openExactAlarmSettings(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        return runCatching {
            val intent = Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM).apply {
                data = Uri.parse("package:${context.packageName}")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            true
        }.getOrDefault(false)
    }

    fun setHttpGlobalSchedule(context: Context, startMs: Long, stopMs: Long) {
        val appCtx = context.applicationContext
        synchronized(lock) {
            val root = loadRoot(appCtx)
            if (startMs <= 0L && stopMs <= 0L) {
                root.remove("httpGlobal")
            } else {
                root.put(
                    "httpGlobal",
                    JSONObject().apply {
                        put("startMs", startMs.coerceAtLeast(0L))
                        put("stopMs", stopMs.coerceAtLeast(0L))
                        put("started", startMs <= 0L)
                    },
                )
            }
            saveRoot(appCtx, root)
        }
        armNextAlarm(appCtx)
    }

    fun clearHttpGlobalSchedule(context: Context) {
        setHttpGlobalSchedule(context, 0L, 0L)
    }

    fun setHttpItemSchedule(
        context: Context,
        taskId: Long,
        startMs: Long,
        stopMs: Long,
        syncTask: Boolean = true,
    ) {
        val appCtx = context.applicationContext
        synchronized(lock) {
            val root = loadRoot(appCtx)
            val items = root.optJSONObject("httpItems") ?: JSONObject()
            if (startMs <= 0L && stopMs <= 0L) {
                items.remove(taskId.toString())
            } else {
                items.put(
                    taskId.toString(),
                    JSONObject().apply {
                        put("startMs", startMs.coerceAtLeast(0L))
                        put("stopMs", stopMs.coerceAtLeast(0L))
                        put("started", startMs <= 0L)
                    },
                )
            }
            root.put("httpItems", items)
            saveRoot(appCtx, root)
        }
        if (syncTask) {
            ChunkedDownloader.getInstance(appCtx).syncScheduleMetadata(taskId, startMs, stopMs)
        }
        armNextAlarm(appCtx)
    }

    fun clearHttpItemSchedule(context: Context, taskId: Long, syncTask: Boolean = true) {
        setHttpItemSchedule(context, taskId, 0L, 0L, syncTask = syncTask)
    }

    fun setTgGlobalSchedule(
        context: Context,
        startMs: Long,
        stopMs: Long,
        orderedFiles: List<Pair<Int, String>>,
    ) {
        val appCtx = context.applicationContext
        synchronized(lock) {
            val root = loadRoot(appCtx)
            if (startMs <= 0L && stopMs <= 0L) {
                root.remove("tgGlobal")
            } else {
                val arr = JSONArray()
                for ((fid, fname) in orderedFiles) {
                    if (fid > 0) {
                        arr.put(
                            JSONObject().apply {
                                put("fileId", fid)
                                put("name", fname)
                            },
                        )
                    }
                }
                root.put(
                    "tgGlobal",
                    JSONObject().apply {
                        put("startMs", startMs.coerceAtLeast(0L))
                        put("stopMs", stopMs.coerceAtLeast(0L))
                        put("started", startMs <= 0L)
                        put("files", arr)
                    },
                )
            }
            saveRoot(appCtx, root)
        }
        armNextAlarm(appCtx)
    }

    fun clearTgGlobalSchedule(context: Context) {
        setTgGlobalSchedule(context, 0L, 0L, emptyList())
    }

    fun setTgItemSchedule(
        context: Context,
        fileId: Int,
        fileName: String,
        startMs: Long,
        stopMs: Long,
    ) {
        if (fileId <= 0) return
        val appCtx = context.applicationContext
        synchronized(lock) {
            val root = loadRoot(appCtx)
            val items = root.optJSONObject("tgItems") ?: JSONObject()
            if (startMs <= 0L && stopMs <= 0L) {
                items.remove(fileId.toString())
            } else {
                items.put(
                    fileId.toString(),
                    JSONObject().apply {
                        put("name", fileName)
                        put("startMs", startMs.coerceAtLeast(0L))
                        put("stopMs", stopMs.coerceAtLeast(0L))
                        put("started", startMs <= 0L)
                    },
                )
            }
            root.put("tgItems", items)
            saveRoot(appCtx, root)
        }
        armNextAlarm(appCtx)
    }

    fun clearTgItemSchedule(context: Context, fileId: Int) {
        setTgItemSchedule(context, fileId, "", 0L, 0L)
    }

    fun getTgItemSchedule(context: Context, fileId: Int): Pair<Long, Long> {
        synchronized(lock) {
            val root = loadRoot(context.applicationContext)
            val obj = root.optJSONObject("tgItems")?.optJSONObject(fileId.toString())
                ?: return 0L to 0L
            val s = if (obj.optBoolean("started", false)) 0L else obj.optLong("startMs", 0L)
            val e = obj.optLong("stopMs", 0L)
            return s to e
        }
    }

    @Volatile
    private var nextKnownDueMs: Long = Long.MAX_VALUE

    fun processDueSchedulesIfDue(context: Context) {
        val now = System.currentTimeMillis()
        if (nextKnownDueMs <= now) {
            processDueSchedules(context)
        }
    }

    fun getSnapshot(context: Context): Map<String, Any?> {
        val appCtx = context.applicationContext
        synchronized(lock) {
            val root = loadRoot(appCtx)
            val hg = root.optJSONObject("httpGlobal")
            val tg = root.optJSONObject("tgGlobal")
            val tgItemsObj = root.optJSONObject("tgItems")
            val tgMap = HashMap<String, Map<String, Long>>()
            if (tgItemsObj != null) {
                for (k in tgItemsObj.keys()) {
                    val o = tgItemsObj.optJSONObject(k) ?: continue
                    val startMs = if (o.optBoolean("started", false)) 0L else o.optLong("startMs", 0L)
                    val stopMs = o.optLong("stopMs", 0L)
                    if (startMs > 0L || stopMs > 0L) {
                        tgMap[k] = mapOf("startMs" to startMs, "stopMs" to stopMs)
                    }
                }
            }
            return mapOf(
                "httpGlobalStartMs" to (if (hg?.optBoolean("started", false) == true) 0L else (hg?.optLong("startMs", 0L) ?: 0L)),
                "httpGlobalStopMs" to (hg?.optLong("stopMs", 0L) ?: 0L),
                "tgGlobalStartMs" to (if (tg?.optBoolean("started", false) == true) 0L else (tg?.optLong("startMs", 0L) ?: 0L)),
                "tgGlobalStopMs" to (tg?.optLong("stopMs", 0L) ?: 0L),
                "tgItems" to tgMap,
                "canExactAlarms" to canScheduleExactAlarms(appCtx),
            )
        }
    }

    fun processDueSchedules(context: Context) {
        val appCtx = context.applicationContext
        val now = System.currentTimeMillis()
        val httpActions = mutableListOf<HttpAction>()
        val tgItemActions = mutableListOf<TgItemAction>()
        val tgGlobalActions = mutableListOf<TgGlobalAction>()
        val httpMetadataUpdates = mutableListOf<Triple<Long, Long, Long>>()

        synchronized(lock) {
            val root = loadRoot(appCtx)
            var dirty = false

            // 1. HTTP Global
            root.optJSONObject("httpGlobal")?.let { hg ->
                val startMs = hg.optLong("startMs", 0L)
                val stopMs = hg.optLong("stopMs", 0L)
                val started = hg.optBoolean("started", false)
                if (stopMs in 1..now) {
                    // If both start and stop passed, only stop (don't start & immediately stop)
                    httpActions.add(HttpAction(null, isStart = false))
                    root.remove("httpGlobal")
                    dirty = true
                } else if (!started && startMs in 1..now) {
                    httpActions.add(HttpAction(null, isStart = true))
                    if (stopMs > now) {
                        hg.put("started", true)
                    } else {
                        root.remove("httpGlobal")
                    }
                    dirty = true
                }
            }

            // 2. HTTP Per-File Items
            root.optJSONObject("httpItems")?.let { items ->
                val toRemove = mutableListOf<String>()
                for (key in items.keys()) {
                    val taskId = key.toLongOrNull() ?: continue
                    val obj = items.optJSONObject(key) ?: continue
                    val startMs = obj.optLong("startMs", 0L)
                    val stopMs = obj.optLong("stopMs", 0L)
                    val started = obj.optBoolean("started", false)
                    if (stopMs in 1..now) {
                        httpActions.add(HttpAction(taskId, isStart = false))
                        toRemove.add(key)
                        httpMetadataUpdates.add(Triple(taskId, 0L, 0L))
                        dirty = true
                    } else if (!started && startMs in 1..now) {
                        httpActions.add(HttpAction(taskId, isStart = true))
                        if (stopMs > now) {
                            obj.put("started", true)
                            httpMetadataUpdates.add(Triple(taskId, 0L, stopMs))
                        } else {
                            toRemove.add(key)
                            httpMetadataUpdates.add(Triple(taskId, 0L, 0L))
                        }
                        dirty = true
                    }
                }
                toRemove.forEach { items.remove(it) }
            }

            // 3. TG Global
            root.optJSONObject("tgGlobal")?.let { tg ->
                val startMs = tg.optLong("startMs", 0L)
                val stopMs = tg.optLong("stopMs", 0L)
                val started = tg.optBoolean("started", false)
                if (stopMs in 1..now) {
                    tgGlobalActions.add(TgGlobalAction(emptyList(), isStart = false))
                    root.remove("tgGlobal")
                    dirty = true
                } else if (!started && startMs in 1..now) {
                    val files = mutableListOf<Pair<Int, String>>()
                    val arr = tg.optJSONArray("files")
                    if (arr != null) {
                        for (i in 0 until arr.length()) {
                            val o = arr.optJSONObject(i) ?: continue
                            val fid = o.optInt("fileId", 0)
                            if (fid > 0) files.add(fid to o.optString("name", ""))
                        }
                    }
                    tgGlobalActions.add(TgGlobalAction(files, isStart = true))
                    if (stopMs > now) {
                        tg.put("started", true)
                    } else {
                        root.remove("tgGlobal")
                    }
                    dirty = true
                }
            }

            // 4. TG Per-File Items
            root.optJSONObject("tgItems")?.let { items ->
                val toRemove = mutableListOf<String>()
                for (key in items.keys()) {
                    val fileId = key.toIntOrNull() ?: continue
                    val obj = items.optJSONObject(key) ?: continue
                    val name = obj.optString("name", "")
                    val startMs = obj.optLong("startMs", 0L)
                    val stopMs = obj.optLong("stopMs", 0L)
                    val started = obj.optBoolean("started", false)
                    if (stopMs in 1..now) {
                        tgItemActions.add(TgItemAction(fileId, name, isStart = false))
                        toRemove.add(key)
                        dirty = true
                    } else if (!started && startMs in 1..now) {
                        tgItemActions.add(TgItemAction(fileId, name, isStart = true))
                        if (stopMs > now) {
                            obj.put("started", true)
                        } else {
                            toRemove.add(key)
                        }
                        dirty = true
                    }
                }
                toRemove.forEach { items.remove(it) }
            }

            if (dirty) {
                saveRoot(appCtx, root)
            }
        }

        val hasAnyStart = httpActions.any { it.isStart } ||
            tgItemActions.any { it.isStart } ||
            tgGlobalActions.any { it.isStart }
        if (hasAnyStart) {
            DownloadForegroundService.updateSource(
                appCtx,
                "sched_boot",
                1,
                "Starting scheduled downloads…",
                -1,
            )
        }

        try {
            val http = ChunkedDownloader.getInstance(appCtx)
            for ((tid, sMs, eMs) in httpMetadataUpdates) {
                http.syncScheduleMetadata(tid, sMs, eMs)
            }
            for (act in httpActions) {
                if (act.isStart) {
                    if (act.taskId == null) {
                        http.resumeAll()
                    } else {
                        // Individual per-file timer bypasses concurrency cap so it starts right away!
                        http.resume(act.taskId, forceBypassLimit = true)
                    }
                } else {
                    if (act.taskId == null) {
                        http.pauseAll()
                    } else {
                        http.pause(act.taskId)
                    }
                }
            }

            if (tgGlobalActions.isNotEmpty() || tgItemActions.isNotEmpty()) {
                val tg = TelegramTdManager.getInstance(appCtx)
                for (gAct in tgGlobalActions) {
                    if (gAct.isStart) {
                        tg.triggerGlobalScheduledStart(gAct.files)
                    } else {
                        tg.pauseAllTg()
                    }
                }
                for (iAct in tgItemActions) {
                    if (iAct.isStart) {
                        tg.triggerScheduledFileStart(iAct.fileId, iAct.fileName)
                    } else {
                        tg.cancelDownload(iAct.fileId)
                    }
                }
            }
        } finally {
            if (hasAnyStart) {
                DownloadForegroundService.updateSource(appCtx, "sched_boot", 0)
            }
            armNextAlarm(appCtx)
        }
    }

    fun armNextAlarm(context: Context) {
        val appCtx = context.applicationContext
        val now = System.currentTimeMillis()
        var nextMs = Long.MAX_VALUE

        synchronized(lock) {
            val root = loadRoot(appCtx)
            fun consider(obj: JSONObject?) {
                if (obj == null) return
                val started = obj.optBoolean("started", false)
                val s = obj.optLong("startMs", 0L)
                val e = obj.optLong("stopMs", 0L)
                if (!started && s > 0L) {
                    nextMs = minOf(nextMs, s.coerceAtLeast(now + 500L))
                }
                if (e > 0L) {
                    nextMs = minOf(nextMs, e.coerceAtLeast(now + 500L))
                }
            }

            consider(root.optJSONObject("httpGlobal"))
            consider(root.optJSONObject("tgGlobal"))
            root.optJSONObject("httpItems")?.let { items ->
                for (k in items.keys()) consider(items.optJSONObject(k))
            }
            root.optJSONObject("tgItems")?.let { items ->
                for (k in items.keys()) consider(items.optJSONObject(k))
            }
        }

        pendingInMemoryFuture?.cancel(false)
        pendingInMemoryFuture = null
        nextKnownDueMs = nextMs

        val am = appCtx.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
        val intent = Intent(appCtx, DownloadAlarmReceiver::class.java).apply {
            action = DownloadAlarmReceiver.ACTION_TRIGGER_SCHEDULE
        }
        val pi = PendingIntent.getBroadcast(
            appCtx,
            ALARM_REQ_CODE,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        if (nextMs == Long.MAX_VALUE) {
            runCatching { am.cancel(pi) }
            DownloadForegroundService.updateSource(appCtx, "timer", 0)
            return
        }

        val delayMs = (nextMs - now).coerceAtLeast(500L)
        if (delayMs <= 24L * 3600_000L) {
            DownloadForegroundService.updateSource(
                appCtx,
                "timer",
                1,
                "تایمر دانلود فعال است",
                -1,
            )
            pendingInMemoryFuture = runCatching {
                inMemoryTimer.schedule(
                    { runCatching { processDueSchedules(appCtx) } },
                    delayMs,
                    TimeUnit.MILLISECONDS,
                )
            }.getOrNull()
        } else {
            DownloadForegroundService.updateSource(appCtx, "timer", 0)
        }

        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                if (am.canScheduleExactAlarms()) {
                    am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, nextMs, pi)
                } else {
                    am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, nextMs, pi)
                }
            } else {
                am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, nextMs, pi)
            }
        }
    }

    private fun loadRoot(context: Context): JSONObject {
        val raw = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_STATE_JSON, null)
        return if (raw.isNullOrBlank()) {
            JSONObject()
        } else {
            runCatching { JSONObject(raw) }.getOrElse { JSONObject() }
        }
    }

    private fun saveRoot(context: Context, root: JSONObject) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_STATE_JSON, root.toString())
            .commit()
    }
}
