package com.innovatorsgeneration.securityagent

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.camera2.CameraManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.SupplicantState
import android.net.wifi.WifiManager
import android.os.Build
import androidx.core.content.ContextCompat

/** Result of one probe, mirroring the Dart CheckState vocabulary. */
data class ProbeResult(val status: String, val detail: String)

/** Shared Wi-Fi / camera probes used by the Flutter channel and the service. */
object SecurityProbes {
    fun wifiPermissions(): Array<String> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            // SSID still needs location on 13+; NEARBY_WIFI_DEVICES gates Wi-Fi APIs.
            arrayOf(
                Manifest.permission.ACCESS_FINE_LOCATION,
                Manifest.permission.NEARBY_WIFI_DEVICES,
            )
        } else {
            arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
        }

    fun hasWifiPermission(context: Context): Boolean =
        wifiPermissions().all {
            ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED
        }

    fun wifiStatus(context: Context): Map<String, Any?> {
        val wifi = context.getSystemService(Context.WIFI_SERVICE) as WifiManager
        val connectivity =
            context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager

        // The active network can be cellular while Wi-Fi is still associated,
        // so look up the Wi-Fi network itself before reading "validated".
        val active = connectivity.getNetworkCapabilities(connectivity.activeNetwork)
        val capabilities =
            if (active?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true) {
                active
            } else {
                @Suppress("DEPRECATION")
                connectivity.allNetworks
                    .mapNotNull { connectivity.getNetworkCapabilities(it) }
                    .firstOrNull { it.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) }
            }
        val validated =
            capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true
        val onWifiTransport = capabilities != null

        @Suppress("DEPRECATION")
        val info = wifi.connectionInfo
        @Suppress("DEPRECATION")
        val supplicantConnected = info != null &&
            info.networkId != -1 &&
            info.supplicantState == SupplicantState.COMPLETED

        var ssid = info?.ssid?.replace("\"", "") ?: ""
        if (ssid == "<unknown ssid>") ssid = ""

        return mapOf(
            "wifiEnabled" to wifi.isWifiEnabled,
            "connected" to (onWifiTransport || supplicantConnected),
            "validated" to validated,
            "ssid" to ssid,
            "permission" to hasWifiPermission(context),
        )
    }

    fun cameraStatus(context: Context): Map<String, Any?> {
        val manager = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val ids = try {
            manager.cameraIdList.toList()
        } catch (e: Exception) {
            emptyList()
        }
        return mapOf(
            "count" to ids.size,
            "ids" to ids,
            "feature" to context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY),
        )
    }

    fun probeWifi(context: Context): ProbeResult {
        val data = wifiStatus(context)
        val enabled = data["wifiEnabled"] == true
        val connected = data["connected"] == true
        val validated = data["validated"] == true
        val ssid = (data["ssid"] as? String).orEmpty()

        if (!enabled) return ProbeResult("offline", "Wi-Fi radio is off")
        if (!connected) return ProbeResult("offline", "Not connected to a Wi-Fi network")

        val parts = mutableListOf<String>()
        if (ssid.isNotEmpty()) parts.add(ssid)
        parts.add("Android")
        if (!validated) parts.add("no validated internet")
        return ProbeResult(
            if (validated) "online" else "degraded",
            parts.joinToString(" · "),
        )
    }

    fun probeCamera(context: Context): ProbeResult {
        val count = (cameraStatus(context)["count"] as? Number)?.toInt() ?: 0
        return if (count > 0) {
            ProbeResult("online", "$count camera${if (count == 1) "" else "s"} detected")
        } else {
            ProbeResult("offline", "No camera hardware reported")
        }
    }
}
