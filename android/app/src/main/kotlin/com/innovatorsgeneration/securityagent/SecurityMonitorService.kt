package com.innovatorsgeneration.securityagent

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.ServiceCompat

/**
 * Foreground service that keeps polling Wi-Fi and camera availability while the
 * Flutter UI is closed, mirroring the Dart state machine:
 *
 *   first reading -> baseline
 *   N matching polls -> confirm change, notify (with 60s cooldown per check/kind)
 *   "unknown" -> ignored
 */
class SecurityMonitorService : Service() {
    companion object {
        const val EXTRA_INTERVAL = "intervalSeconds"
        const val EXTRA_CONFIRMATIONS = "confirmations"
        const val EXTRA_ALERTS = "alertsEnabled"
        const val CHANNEL_STATUS = "security_agent_status"
        const val CHANNEL_ALERTS = "security_agent_alerts"
        private const val PREFS = "security_agent_service"
        private const val NOTIF_ONGOING = 7001
        private const val NOTIF_ALERT_BASE = 7100
        private const val COOLDOWN_MS = 60_000L

        @Volatile
        var running: Boolean = false
            private set
    }

    private data class Track(var confirmed: String? = null, var pending: Int = 0)

    private val handler = Handler(Looper.getMainLooper())
    private val tracks = mutableMapOf("wifi" to Track(), "camera" to Track())
    private val labels = mapOf("wifi" to "Wi-Fi", "camera" to "Camera")
    private val lastStatus = mutableMapOf<String, String>()
    private val lastAlertAt = mutableMapOf<String, Long>()
    private var intervalSeconds = 15
    private var confirmations = 2
    private var alertsEnabled = true

    private val tick = object : Runnable {
        override fun run() {
            poll()
            handler.postDelayed(this, intervalSeconds * 1000L)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        running = true
        createChannels()
        val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
        intervalSeconds = prefs.getInt(EXTRA_INTERVAL, 15).coerceIn(5, 3600)
        confirmations = prefs.getInt(EXTRA_CONFIRMATIONS, 2).coerceIn(1, 10)
        alertsEnabled = prefs.getBoolean(EXTRA_ALERTS, true)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
        intervalSeconds = (intent?.getIntExtra(EXTRA_INTERVAL, intervalSeconds)
            ?: intervalSeconds).coerceIn(5, 3600)
        confirmations = (intent?.getIntExtra(EXTRA_CONFIRMATIONS, confirmations)
            ?: confirmations).coerceIn(1, 10)
        alertsEnabled = intent?.getBooleanExtra(EXTRA_ALERTS, alertsEnabled) ?: alertsEnabled
        prefs.edit()
            .putInt(EXTRA_INTERVAL, intervalSeconds)
            .putInt(EXTRA_CONFIRMATIONS, confirmations)
            .putBoolean(EXTRA_ALERTS, alertsEnabled)
            .apply()

        startInForeground()
        handler.removeCallbacks(tick)
        poll()
        handler.postDelayed(tick, intervalSeconds * 1000L)
        return START_STICKY
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        running = false
        super.onDestroy()
    }

    // -- polling ------------------------------------------------------------
    private fun poll() {
        val wifi = SecurityProbes.probeWifi(applicationContext)
        val camera = SecurityProbes.probeCamera(applicationContext)
        evaluate("wifi", wifi)
        evaluate("camera", camera)
        lastStatus["wifi"] = wifi.status
        lastStatus["camera"] = camera.status
        updateOngoing()
    }

    private fun evaluate(id: String, probe: ProbeResult) {
        if (probe.status == "unknown") return
        val track = tracks.getValue(id)
        val confirmed = track.confirmed
        if (confirmed == null) {
            track.confirmed = probe.status
            return
        }
        if (probe.status == confirmed) {
            track.pending = 0
            return
        }
        track.pending += 1
        if (track.pending < confirmations) return

        track.pending = 0
        track.confirmed = probe.status

        if (!alertsEnabled) return
        val kind = if (probe.status == "online") "recovered" else probe.status
        val key = "$id:$kind"
        val now = System.currentTimeMillis()
        val last = lastAlertAt[key] ?: 0L
        if (now - last < COOLDOWN_MS) return
        lastAlertAt[key] = now

        val label = labels[id] ?: id
        val title: String
        val message: String
        when (kind) {
            "recovered" -> {
                title = "$label recovered"
                message = "$label is back online. ${probe.detail}"
            }
            "degraded" -> {
                title = "$label degraded"
                message = "$label is connected but degraded. ${probe.detail}"
            }
            else -> {
                title = "$label offline"
                message = "$label went offline. ${probe.detail}"
            }
        }
        notifyAlert(id, title, message)
    }

    // -- notifications ------------------------------------------------------
    private fun createChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val status = NotificationChannel(
            CHANNEL_STATUS,
            "Monitoring status",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "Ongoing status while background monitoring runs"
            setShowBadge(false)
        }
        val alerts = NotificationChannel(
            CHANNEL_ALERTS,
            "Security alerts",
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "Wi-Fi or camera outages and recoveries"
            enableVibration(true)
        }
        manager.createNotificationChannel(status)
        manager.createNotificationChannel(alerts)
    }

    private fun startInForeground() {
        val notification = buildOngoing("Starting monitoring…")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            ServiceCompat.startForeground(
                this,
                NOTIF_ONGOING,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
            )
        } else {
            startForeground(NOTIF_ONGOING, notification)
        }
    }

    private fun updateOngoing() {
        val text = listOf("wifi", "camera").joinToString(" · ") { id ->
            "${labels[id]}: ${lastStatus[id] ?: "unknown"}"
        }
        try {
            NotificationManagerCompat.from(this)
                .notify(NOTIF_ONGOING, buildOngoing(text))
        } catch (e: SecurityException) {
            // Notifications are not permitted; monitoring still runs.
        }
    }

    private fun buildOngoing(text: String): Notification =
        NotificationCompat.Builder(this, CHANNEL_STATUS)
            .setSmallIcon(android.R.drawable.ic_lock_idle_lock)
            .setContentTitle("Security Agent")
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentIntent(contentIntent())
            .build()

    private fun notifyAlert(id: String, title: String, message: String) {
        val manager = NotificationManagerCompat.from(this)
        if (!manager.areNotificationsEnabled()) return
        val notification = NotificationCompat.Builder(this, CHANNEL_ALERTS)
            .setSmallIcon(android.R.drawable.stat_sys_warning)
            .setContentTitle(title)
            .setContentText(message)
            .setStyle(NotificationCompat.BigTextStyle().bigText(message))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setAutoCancel(true)
            .setContentIntent(contentIntent())
            .build()
        val notificationId = NOTIF_ALERT_BASE + if (id == "wifi") 0 else 1
        try {
            manager.notify(notificationId, notification)
        } catch (e: SecurityException) {
            // POST_NOTIFICATIONS not granted.
        }
    }

    private fun contentIntent(): PendingIntent? {
        val launch = packageManager.getLaunchIntentForPackage(packageName)?.apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        } ?: return null
        return PendingIntent.getActivity(
            this,
            0,
            launch,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}
