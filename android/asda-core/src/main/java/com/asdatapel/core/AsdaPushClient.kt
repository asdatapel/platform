package com.asdatapel.core

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.os.Build
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import java.net.URLEncoder

@Serializable
data class AsdaPushTestResponse(
    val ok: Boolean = true,
    val sent: Int = 0,
    val failed: Int = 0,
)

/**
 * Standardized push device registration client targeting `/api/v1/<app>/push/devices`.
 */
class AsdaPushClient(
    private val http: AsdaHttpClient,
    private val appId: String,
    private val devicesPath: String = "/api/v1/$appId/push/devices",
    private val testPath: String = "/api/v1/$appId/push/test",
) {
    @Serializable
    private data class RegisterReq(
        @SerialName("device_token") val deviceToken: String,
        @SerialName("app_id") val appId: String,
        val platform: String = "android",
        @SerialName("device_name") val deviceName: String = "",
    )

    suspend fun registerDevice(deviceToken: String, deviceName: String = Build.MODEL ?: "Android") {
        val trimmed = deviceToken.trim()
        if (trimmed.isEmpty()) return
        http.requestText(
            method = "POST",
            path = devicesPath,
            bodyJson = http.json.encodeToString(RegisterReq(trimmed, appId, "android", deviceName)),
            triggerUnauthorizedHandler = false,
        )
    }

    suspend fun unregisterDevice(deviceToken: String) {
        val trimmed = deviceToken.trim()
        if (trimmed.isEmpty()) return
        val encoded = URLEncoder.encode(trimmed, "UTF-8")
        runCatching {
            http.requestText("DELETE", "$devicesPath/$encoded", triggerUnauthorizedHandler = false)
        }
    }

    suspend fun sendTestPush(): AsdaPushTestResponse =
        http.json.decodeFromString(http.requestText("POST", testPath, "{}"))
}

object AsdaNotificationHelper {
    fun ensureChannel(
        context: Context,
        channelId: String,
        channelName: String,
        description: String = "",
        importance: Int = NotificationManager.IMPORTANCE_DEFAULT,
    ) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val mgr = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (mgr.getNotificationChannel(channelId) == null) {
                val ch = NotificationChannel(channelId, channelName, importance).apply {
                    this.description = description
                }
                mgr.createNotificationChannel(ch)
            }
        }
    }
}
