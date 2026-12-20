package com.asdatapel.core

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString

@Serializable
data class AsdaUser(
    val id: Long = 0,
    val email: String = "",
    @SerialName("display_name") val displayName: String = "",
    @SerialName("created_at") val createdAt: Long = 0,
    @SerialName("updated_at") val updatedAt: Long = 0,
)

@Serializable
data class AsdaAuthResponse(
    val token: String = "",
    val user: AsdaUser = AsdaUser(),
)

@Serializable
data class AsdaPATInfo(
    val id: Long = 0,
    val name: String = "",
    val scopes: String = "",
    @SerialName("created_at") val createdAt: Long = 0,
    @SerialName("expires_at") val expiresAt: Long? = null,
    @SerialName("last_used_at") val lastUsedAt: Long? = null,
    @SerialName("revoked_at") val revokedAt: Long? = null,
)

@Serializable
data class AsdaPATCreated(
    val id: Long = 0,
    val name: String = "",
    val scopes: String = "",
    val token: String = "",
)

/**
 * Standardized per-app auth client targeting `/api/v1/<app>/auth` endpoints.
 */
class AsdaAuthClient(
    private val http: AsdaHttpClient,
    appId: String,
    private val authPrefix: String = "/api/v1/$appId/auth",
) {
    @Serializable private data class EmailCodeReq(val email: String)
    @Serializable private data class EmailVerifyReq(
        val email: String,
        val code: String,
        @SerialName("display_name") val displayName: String = "",
        @SerialName("device_name") val deviceName: String = "",
    )
    @Serializable private data class GoogleReq(
        @SerialName("id_token") val idToken: String,
        @SerialName("device_name") val deviceName: String = "",
    )
    @Serializable private data class UpdateMeReq(@SerialName("display_name") val displayName: String)
    @Serializable private data class CreatePATReq(
        val name: String,
        val scopes: String = "mcp:read mcp:write",
        @SerialName("expires_days") val expiresDays: Long = 90,
    )
    @Serializable private data class ListPATsResp(val tokens: List<AsdaPATInfo> = emptyList())

    suspend fun requestEmailCode(email: String) {
        http.requestText(
            method = "POST",
            path = "$authPrefix/email/request",
            bodyJson = http.json.encodeToString(EmailCodeReq(email)),
            authenticated = false,
            triggerUnauthorizedHandler = false,
        )
    }

    suspend fun verifyEmailCode(
        email: String,
        code: String,
        displayName: String = "",
        deviceName: String = "Android",
    ): AsdaAuthResponse {
        val raw = http.requestText(
            method = "POST",
            path = "$authPrefix/email/verify",
            bodyJson = http.json.encodeToString(EmailVerifyReq(email, code, displayName, deviceName)),
            authenticated = false,
            triggerUnauthorizedHandler = false,
        )
        return http.json.decodeFromString(raw)
    }

    suspend fun signInWithGoogle(idToken: String, deviceName: String = "Android"): AsdaAuthResponse {
        val raw = http.requestText(
            method = "POST",
            path = "$authPrefix/google",
            bodyJson = http.json.encodeToString(GoogleReq(idToken, deviceName)),
            authenticated = false,
            triggerUnauthorizedHandler = false,
        )
        return http.json.decodeFromString(raw)
    }

    suspend fun getMe(): AsdaUser =
        http.json.decodeFromString(http.requestText("GET", "$authPrefix/me"))

    suspend fun updateMe(displayName: String): AsdaUser =
        http.json.decodeFromString(
            http.requestText("PUT", "$authPrefix/me", http.json.encodeToString(UpdateMeReq(displayName)))
        )

    suspend fun deleteMe() {
        http.requestText("DELETE", "$authPrefix/me")
    }

    suspend fun logout() {
        runCatching {
            http.requestText("POST", "$authPrefix/logout", "{}", triggerUnauthorizedHandler = false)
        }
    }

    suspend fun listPATs(): List<AsdaPATInfo> =
        http.json.decodeFromString<ListPATsResp>(http.requestText("GET", "$authPrefix/tokens")).tokens

    suspend fun createPAT(name: String, scopes: String = "mcp:read mcp:write", expiresDays: Long = 90): AsdaPATCreated =
        http.json.decodeFromString(
            http.requestText("POST", "$authPrefix/tokens", http.json.encodeToString(CreatePATReq(name, scopes, expiresDays)))
        )

    suspend fun revokePAT(id: Long) {
        http.requestText("DELETE", "$authPrefix/tokens/$id")
    }
}
