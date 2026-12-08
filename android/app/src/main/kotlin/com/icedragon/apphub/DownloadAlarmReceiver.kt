package com.icedragon.apphub

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.PowerManager

/**
 * Wakes up Omnix when a scheduled download Start or Auto-Stop timer fires
 * (even if the app UI was completely closed) or re-arms alarms after reboot.
 */
class DownloadAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val appCtx = context.applicationContext
        val pendingResult = goAsync()
        val pm = appCtx.getSystemService(Context.POWER_SERVICE) as? PowerManager
        val wl = runCatching {
            pm?.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "Omnix::ScheduleTriggerWakeLock",
            )?.apply {
                setReferenceCounted(false)
                acquire(60_000L)
            }
        }.getOrNull()

        Thread {
            try {
                DownloadScheduleManager.processDueSchedules(appCtx)
            } catch (_: Throwable) {
            } finally {
                runCatching { if (wl?.isHeld == true) wl.release() }
                runCatching { pendingResult.finish() }
            }
        }.start()
    }

    companion object {
        const val ACTION_TRIGGER_SCHEDULE = "com.icedragon.apphub.ACTION_TRIGGER_SCHEDULE"
    }
}
