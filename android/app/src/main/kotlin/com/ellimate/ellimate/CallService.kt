package com.ellimate.ellimate

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * Keeps an ElliMate meeting running while the app is in the background or
 * the screen is locked: a foreground service with an ongoing notification
 * ("Return to call" / "Leave"). It runs only while the user is in a call
 * and is stopped as soon as they leave. It records nothing; the call
 * itself (LiveKit/WebRTC) runs in the app.
 */
class CallService : Service() {

    companion object {
        private const val CHANNEL_ID = "ongoing_call_channel"
        private const val NOTIFICATION_ID = 4711
        private const val ACTION_START = "com.ellimate.ellimate.call.START"
        private const val ACTION_LEAVE = "com.ellimate.ellimate.call.LEAVE"
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_MIC = "mic"
        private const val WAKE_LOCK_TAG = "ElliMate:call"
        private const val WAKE_LOCK_MAX_MS = 4L * 60 * 60 * 1000 // safety limit

        /** Set by MainActivity: asks the Flutter call screen to leave. */
        @Volatile
        var onLeaveRequested: (() -> Unit)? = null

        @Volatile
        var isRunning = false
            private set

        fun start(context: Context, title: String, micActive: Boolean) {
            val intent = Intent(context, CallService::class.java)
                .setAction(ACTION_START)
                .putExtra(EXTRA_TITLE, title)
                .putExtra(EXTRA_MIC, micActive)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, CallService::class.java))
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_LEAVE) {
            val leave = onLeaveRequested
            if (leave != null) leave() else stopSelf()
            return START_NOT_STICKY
        }
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: "Meeting"
        val micActive = intent?.getBooleanExtra(EXTRA_MIC, false) ?: false
        goForeground(title, micActive)
        holdWakeLock()
        isRunning = true
        // If Android kills the app, do not restart a call screen-less.
        return START_NOT_STICKY
    }

    private fun goForeground(title: String, micActive: Boolean) {
        val notification = buildNotification(title)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            // Microphone type only when the microphone is allowed (Android 14
            // refuses it otherwise); listen-only calls use media playback.
            val micGranted = checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
                PackageManager.PERMISSION_GRANTED
            val type = if (micActive && micGranted && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            } else {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
            }
            startForeground(NOTIFICATION_ID, notification, type)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun buildNotification(title: String): Notification {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            manager.getNotificationChannel(CHANNEL_ID) == null
        ) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "Ongoing call", NotificationManager.IMPORTANCE_LOW)
                    .apply {
                        description = "Shown while you are in a meeting"
                        setShowBadge(false)
                    }
            )
        }

        val immutable = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_IMMUTABLE
        } else {
            0
        }
        val openApp = (packageManager.getLaunchIntentForPackage(packageName)
            ?: Intent(this, MainActivity::class.java))
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
        val contentIntent = PendingIntent.getActivity(
            this, 0, openApp, PendingIntent.FLAG_UPDATE_CURRENT or immutable
        )
        val leaveIntent = PendingIntent.getService(
            this, 1,
            Intent(this, CallService::class.java).setAction(ACTION_LEAVE),
            PendingIntent.FLAG_UPDATE_CURRENT or immutable
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this).setPriority(Notification.PRIORITY_LOW)
        }
        builder
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(title)
            .setContentText("Call in progress · tap to return")
            .setOngoing(true)
            .setCategory(Notification.CATEGORY_CALL)
            .setContentIntent(contentIntent)
            .setUsesChronometer(true)
            .setShowWhen(true)
            .setWhen(System.currentTimeMillis())
        @Suppress("DEPRECATION")
        builder.addAction(Notification.Action.Builder(0, "Leave", leaveIntent).build())
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.build()
    }

    /** Keeps the CPU running for call audio while the screen is off. */
    private fun holdWakeLock() {
        if (wakeLock?.isHeld == true) return
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, WAKE_LOCK_TAG).apply {
            setReferenceCounted(false)
            acquire(WAKE_LOCK_MAX_MS)
        }
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // The app was swiped away: the call ends with it.
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        isRunning = false
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        super.onDestroy()
    }
}
