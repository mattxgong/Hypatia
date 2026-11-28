package com.mattxgong.hypatia

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * Keeps Hypatia running while it uploads to the paired computer.
 *
 * The upload itself stays in Dart, on the connection that pins the computer's
 * self-signed certificate; Android's own upload services can't pin it. This
 * service only shows the "Uploading" notification, which keeps the process
 * alive in the background, and holds a CPU wake lock so a locked phone keeps
 * sending.
 */
class UploadService : Service() {
    companion object {
        private const val CHANNEL_ID = "uploads"
        private const val NOTIFICATION_ID = 7301
        private const val EXTRA_TEXT = "text"
        private const val EXTRA_PROGRESS = "progress"

        /** Longest an upload may hold the wake lock. */
        private const val WAKE_LOCK_MS = 3L * 60 * 60 * 1000

        // Both are only touched on the main thread (method channel, service callbacks).
        private var running = false

        /**
         * Stop was asked before the service had started. It starts, then stops:
         * stopping a foreground service before startForeground can crash.
         */
        private var stopWhenStarted = false

        fun start(context: Context, text: String) {
            stopWhenStarted = false
            val intent = Intent(context, UploadService::class.java).putExtra(EXTRA_TEXT, text)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        /** Updates the notification in place (same ID as the service's). */
        fun update(context: Context, text: String, progress: Int) {
            val manager = context.getSystemService(NotificationManager::class.java)
            manager.notify(NOTIFICATION_ID, build(context, text, progress))
        }

        fun stop(context: Context) {
            if (running) {
                context.stopService(Intent(context, UploadService::class.java))
            } else {
                stopWhenStarted = true
            }
        }

        private fun build(context: Context, text: String, progress: Int): Notification {
            val manager = context.getSystemService(NotificationManager::class.java)
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                manager.createNotificationChannel(
                    NotificationChannel(CHANNEL_ID, "Uploads", NotificationManager.IMPORTANCE_LOW)
                        .apply { description = "Shown while files upload to your computer" },
                )
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }
            val open = PendingIntent.getActivity(
                context,
                0,
                context.packageManager.getLaunchIntentForPackage(context.packageName),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            return builder
                .setSmallIcon(android.R.drawable.stat_sys_upload)
                .setContentTitle("Uploading to Hypatia")
                .setContentText(text)
                .setContentIntent(open)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setProgress(100, progress.coerceIn(0, 100), progress < 0)
                .build()
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notification = build(this, intent?.getStringExtra(EXTRA_TEXT) ?: "", -1)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        running = true
        if (stopWhenStarted) {
            stopWhenStarted = false
            stopSelf()
            return START_NOT_STICKY
        }
        if (wakeLock == null) {
            wakeLock = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "hypatia:upload")
                .apply { acquire(WAKE_LOCK_MS) }
        }
        // If Android kills the app, the upload is gone too: don't restart.
        return START_NOT_STICKY
    }

    /** Android 15 limits data-sync services to 6 hours a day. */
    override fun onTimeout(startId: Int, fgsType: Int) {
        stopSelf()
    }

    override fun onDestroy() {
        wakeLock?.takeIf { it.isHeld }?.release()
        wakeLock = null
        running = false
        super.onDestroy()
    }
}
