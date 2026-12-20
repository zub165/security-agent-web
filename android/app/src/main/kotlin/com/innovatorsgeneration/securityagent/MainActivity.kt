package com.innovatorsgeneration.securityagent

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "com.securityagent.security_agent/checks"
    private val wifiPermissionRequest = 4101
    private val notificationsPermissionRequest = 4102
    private var pendingWifiResult: MethodChannel.Result? = null
    private var pendingStartResult: MethodChannel.Result? = null
    private var pendingStartConfig: Map<String, Any?>? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // FlutterActivity is not a ComponentActivity, so EdgeToEdge.enable()
        // is unavailable; this is its equivalent for a plain Activity.
        WindowCompat.setDecorFitsSystemWindows(window, false)
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "wifi" -> result.success(SecurityProbes.wifiStatus(applicationContext))
                    "camera" -> result.success(SecurityProbes.cameraStatus(applicationContext))
                    "requestWifiPermission" -> requestWifiPermission(result)
                    "backgroundStatus" -> result.success(SecurityMonitorService.running)
                    "startBackground" -> startBackground(call.arguments as? Map<*, *>, result)
                    "stopBackground" -> {
                        stopService(Intent(this, SecurityMonitorService::class.java))
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun requestWifiPermission(result: MethodChannel.Result) {
        if (SecurityProbes.hasWifiPermission(this)) {
            result.success(true)
            return
        }
        if (pendingWifiResult != null) {
            result.success(false)
            return
        }
        pendingWifiResult = result
        requestPermissions(SecurityProbes.wifiPermissions(), wifiPermissionRequest)
    }

    private fun startBackground(args: Map<*, *>?, result: MethodChannel.Result) {
        val config = mapOf(
            "intervalSeconds" to ((args?.get("intervalSeconds") as? Number)?.toInt() ?: 15)
                .coerceIn(5, 3600),
            "confirmations" to ((args?.get("confirmations") as? Number)?.toInt() ?: 2)
                .coerceIn(1, 10),
            "alertsEnabled" to (args?.get("alertsEnabled") as? Boolean ?: true),
        )

        // Android 13+ needs POST_NOTIFICATIONS to show the ongoing and alert
        // notifications. Ask once, then start monitoring regardless of answer.
        val needsNotificationPermission =
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED
        if (needsNotificationPermission) {
            if (pendingStartResult != null) {
                result.success(false)
                return
            }
            pendingStartResult = result
            pendingStartConfig = config
            requestPermissions(
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                notificationsPermissionRequest,
            )
            return
        }
        launchMonitorService(config)
        result.success(true)
    }

    private fun launchMonitorService(config: Map<String, Any?>) {
        val intent = Intent(this, SecurityMonitorService::class.java).apply {
            putExtra(SecurityMonitorService.EXTRA_INTERVAL, config["intervalSeconds"] as Int)
            putExtra(SecurityMonitorService.EXTRA_CONFIRMATIONS, config["confirmations"] as Int)
            putExtra(SecurityMonitorService.EXTRA_ALERTS, config["alertsEnabled"] as Boolean)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        when (requestCode) {
            wifiPermissionRequest -> {
                val granted = grantResults.isNotEmpty() &&
                    grantResults.all { it == PackageManager.PERMISSION_GRANTED }
                pendingWifiResult?.success(granted)
                pendingWifiResult = null
            }
            notificationsPermissionRequest -> {
                pendingStartConfig?.let { launchMonitorService(it) }
                pendingStartResult?.success(true)
                pendingStartConfig = null
                pendingStartResult = null
            }
        }
    }
}
