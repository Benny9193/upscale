package com.photoupscaler.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** Keeps a batch running with the screen off or another app in front, and shows its progress. */
class UpscaleService : Service() {
    private val scope = MainScope()
    private val notifications by lazy { getSystemService(NotificationManager::class.java) }
    private var wakeLock: PowerManager.WakeLock? = null
    private var current: Job? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Sent only so that the service holds access to photos added during a batch.
        if (intent?.action == ADD) {
            if (!Batch.running) stopSelf()
            return START_NOT_STICKY
        }
        if (intent == null || intent.action == CANCEL) {
            Batch.cancel()
            if (!Batch.running) stopSelf()
            return START_NOT_STICKY
        }
        notifications.createNotificationChannel(
            NotificationChannel(CHANNEL, "Upscaling progress", NotificationManager.IMPORTANCE_LOW),
        )
        // "Media processing" is the matching service type, but only exists from Android 15.
        val type = if (Build.VERSION.SDK_INT >= 35) ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING
        else ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
        startForeground(PROGRESS_ID, progressNotification(), type)

        // Without this the processor can sleep soon after the screen goes off.
        releaseWakeLock()
        wakeLock = getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "PhotoUpscaler:batch")
            .apply { acquire(6 * 60 * 60 * 1000L) }

        val job = Batch.run(
            scope, this,
            intent.getIntExtra(SCALE, 2),
            intent.getBooleanExtra(PNG, false),
            intent.getBooleanExtra(ACCELERATE, true),
        )
        current = job
        scope.launch {
            while (job.isActive) {
                notifications.notify(PROGRESS_ID, progressNotification())
                delay(1000)
            }
            job.join()
            // A newer batch may have started meanwhile; it owns the service now.
            if (current !== job) return@launch
            stopForeground(STOP_FOREGROUND_REMOVE)
            notifications.notify(DONE_ID, builder().setContentText(Batch.status).setStyle(Notification.BigTextStyle().bigText(Batch.status)).setAutoCancel(true).build())
            stopSelf()
        }
        return START_NOT_STICKY
    }

    /** Android 15 limits how long this kind of service may run in a day. */
    override fun onTimeout(startId: Int, fgsType: Int) {
        Batch.cancel()
        stopSelf()
    }

    override fun onDestroy() {
        scope.cancel()
        releaseWakeLock()
        super.onDestroy()
    }

    private fun releaseWakeLock() {
        wakeLock?.let { if (it.isHeld) it.release() }
    }

    private fun builder() = Notification.Builder(this, CHANNEL)
        .setSmallIcon(R.drawable.ic_fg)
        .setContentTitle("Photo Upscaler")
        .setContentIntent(
            PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE),
        )

    private fun progressNotification(): Notification {
        val percent = (Batch.progress * 100).toInt()
        val cancel = PendingIntent.getService(
            this, 1, Intent(this, UpscaleService::class.java).setAction(CANCEL), PendingIntent.FLAG_IMMUTABLE,
        )
        return builder()
            .setContentText(Batch.status)
            .setSubText(listOf("$percent%", Batch.timeLeft).filter { it.isNotEmpty() }.joinToString(" · "))
            .setProgress(100, percent, percent == 0)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            .addAction(Notification.Action.Builder(null as Icon?, "Cancel", cancel).build())
            .build()
    }

    companion object {
        const val SCALE = "scale"
        const val PNG = "png"
        const val ACCELERATE = "accelerate"
        const val ADD = "com.photoupscaler.app.ADD"
        private const val CANCEL = "com.photoupscaler.app.CANCEL"
        private const val CHANNEL = "progress"
        private const val PROGRESS_ID = 1
        private const val DONE_ID = 2
    }
}
