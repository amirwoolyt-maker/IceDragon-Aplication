package com.icedragon.apphub

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.content.ContextCompat
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * Foreground dataSync Service + partial WakeLock so both HTTP(S) downloads
 * and Telegram TDLib downloads continue uninterrupted even when the user
 * switches apps or locks the screen.
 */
class DownloadForegroundService : Service() {

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannel(this)
        acquireWakeLock()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            isRunning.set(false)
            releaseWakeLock()
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        if (intent?.action == ACTION_PAUSE_ALL || intent?.action == ACTION_RESUME_ALL) {
            val act = intent.action!!
            val listener = actionListener
            if (listener != null) {
                listener.invoke(act)
            } else {
                Thread {
                    runCatching {
                        val downloader = ChunkedDownloader.getInstance(applicationContext)
                        val tg = TelegramTdManager.getInstance(applicationContext)
                        if (act == ACTION_PAUSE_ALL) {
                            downloader.pauseAll()
                            tg.pauseAllTg()
                        } else {
                            downloader.resumeAll()
                        }
                    }
                }.start()
            }
            return START_STICKY
        }

        isRunning.set(true)
        acquireWakeLock()
        val notification = buildNotification(this)
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIF_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
            } else {
                startForeground(NOTIF_ID, notification)
            }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        isRunning.set(false)
        releaseWakeLock()
        super.onDestroy()
    }

    private fun acquireWakeLock() {
        val current = wakeLock
        if (current == null || !current.isHeld) {
            runCatching {
                val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                wakeLock = pm.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "Omnix::DownloadWakeLock",
                ).apply {
                    setReferenceCounted(false)
                    acquire(6L * 60L * 60L * 1000L)
                }
            }
        }
        val curWifi = wifiLock
        if (curWifi == null || !curWifi.isHeld) {
            runCatching {
                val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                @Suppress("DEPRECATION")
                val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                } else {
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF
                }
                wifiLock = wm.createWifiLock(mode, "Omnix::DownloadWifiLock").apply {
                    setReferenceCounted(false)
                    acquire()
                }
            }
        }
    }

    private fun releaseWakeLock() {
        runCatching {
            wakeLock?.let { if (it.isHeld) it.release() }
        }
        wakeLock = null
        runCatching {
            wifiLock?.let { if (it.isHeld) it.release() }
        }
        wifiLock = null
    }

    data class SourceProgress(
        val activeCount: Int,
        val label: String,
        val progressPercent: Int,
    )

    companion object {
        private const val CHANNEL_ID = "omnix_downloads_channel"
        private const val NOTIF_ID = 42081
        private const val ACTION_STOP = "com.icedragon.apphub.STOP_DOWNLOAD_SERVICE"
        const val ACTION_PAUSE_ALL = "com.icedragon.apphub.PAUSE_ALL_DOWNLOADS"
        const val ACTION_RESUME_ALL = "com.icedragon.apphub.RESUME_ALL_DOWNLOADS"

        @Volatile
        var actionListener: ((String) -> Unit)? = null

        private val sources = ConcurrentHashMap<String, SourceProgress>()
        private val isRunning = AtomicBoolean(false)
        private val lastNotifyMs = AtomicLong(0L)

        fun updateSource(
            context: Context,
            sourceKey: String,
            activeCount: Int,
            label: String = "",
            progressPercent: Int = -1,
        ) {
            val appCtx = context.applicationContext
            if (activeCount <= 0) {
                sources.remove(sourceKey)
            } else {
                sources[sourceKey] = SourceProgress(activeCount, label, progressPercent)
            }

            val totalActive = sources.values.sumOf { it.activeCount }
            if (totalActive <= 0) {
                if (isRunning.getAndSet(false)) {
                    runCatching {
                        appCtx.startService(
                            Intent(appCtx, DownloadForegroundService::class.java).apply {
                                action = ACTION_STOP
                            },
                        )
                    }
                }
                return
            }

            val now = System.currentTimeMillis()
            if (!isRunning.get()) {
                lastNotifyMs.set(now)
                runCatching {
                    ContextCompat.startForegroundService(
                        appCtx,
                        Intent(appCtx, DownloadForegroundService::class.java),
                    )
                }
                return
            }

            if (now - lastNotifyMs.get() >= 500L) {
                lastNotifyMs.set(now)
                ensureChannel(appCtx)
                val nm = appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.notify(NOTIF_ID, buildNotification(appCtx))
            }
        }

        private fun ensureChannel(context: Context) {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (nm.getNotificationChannel(CHANNEL_ID) != null) return
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Omnix Downloads",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Active background downloads for Omnix"
                setShowBadge(false)
            }
            nm.createNotificationChannel(channel)
        }

        private fun buildNotification(context: Context): Notification {
            val snapshot = sources.values.toList()
            val totalActive = snapshot.sumOf { it.activeCount }.coerceAtLeast(1)
            val first = snapshot.firstOrNull { it.label.isNotBlank() } ?: snapshot.firstOrNull()
            val title = if (totalActive == 1 && first != null && first.label.isNotBlank()) {
                first.label
            } else {
                "Omnix · $totalActive active download(s)"
            }
            val pct = first?.progressPercent ?: -1
            val contentText = if (pct in 0..100) {
                "Downloading in background ($pct%)"
            } else {
                "Downloading in background…"
            }

            val openAppIntent = context.packageManager.getLaunchIntentForPackage(context.packageName)
            val pendingIntent = openAppIntent?.let {
                PendingIntent.getActivity(
                    context,
                    0,
                    it,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
            }

            val builder = Notification.Builder(context, CHANNEL_ID)
                .setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentTitle(title)
                .setContentText(contentText)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setCategory(Notification.CATEGORY_PROGRESS)

            if (pct in 0..100) {
                builder.setProgress(100, pct, false)
            } else {
                builder.setProgress(0, 0, true)
            }
            if (pendingIntent != null) {
                builder.setContentIntent(pendingIntent)
            }
            val pausePi = PendingIntent.getService(
                context,
                1,
                Intent(context, DownloadForegroundService::class.java).setAction(ACTION_PAUSE_ALL),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val resumePi = PendingIntent.getService(
                context,
                2,
                Intent(context, DownloadForegroundService::class.java).setAction(ACTION_RESUME_ALL),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            builder.addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_media_pause,
                    "Pause All",
                    pausePi,
                ).build(),
            )
            builder.addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_media_play,
                    "Resume",
                    resumePi,
                ).build(),
            )
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            }
            return builder.build()
        }
    }
}
