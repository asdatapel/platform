package com.asdatapel.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

class AsdaHttpException(
    val statusCode: Int,
    val code: String = "server_error",
    message: String,
) : IOException(message)

@Serializable
data class AsdaErrorEnvelope(
    val error: String = "",
    val code: String = "",
)

@Serializable
data class AsdaOKResponse(
    val ok: Boolean = true,
)

data class AsdaRawResponse(
    val statusCode: Int,
    val body: ByteArray,
    val headers: Map<String, List<String>>,
) {
    val bodyText: String get() = String(body, Charsets.UTF_8)
    fun header(name: String): String? =
        headers.entries.firstOrNull { it.key != null && it.key.equals(name, ignoreCase = true) }?.value?.firstOrNull()
}

data class AsdaConditionalResult<T>(
    val value: T?,
    val etag: String?,
    val notModified: Boolean,
)

/**
 * Standardized HTTP client with Bearer auth injection, JSON error envelope decoding,
 * conditional ETag support, and a centralized 401 sign-out callback.
 */
class AsdaHttpClient(
    private val baseUrlProvider: () -> String,
    private val tokenProvider: () -> String?,
    var onUnauthorized: (() -> Unit)? = null,
    val json: Json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    },
    private val connectTimeoutMs: Int = 15_000,
    private val readTimeoutMs: Int = 30_000,
) {
    fun buildUrl(path: String): String {
        val base = baseUrlProvider().trim().trimEnd('/')
        val cleanPath = if (path.startsWith("/")) path else "/$path"
        return "$base$cleanPath"
    }

    suspend fun healthCheck(): String =
        requestText("GET", "/healthz", authenticated = false, triggerUnauthorizedHandler = false).trim()

    suspend fun requestText(
        method: String,
        path: String,
        bodyJson: String? = null,
        headers: Map<String, String> = emptyMap(),
        authenticated: Boolean = true,
        triggerUnauthorizedHandler: Boolean = true,
        readTimeoutOverrideMs: Int? = null,
    ): String {
        val raw = requestRaw(
            method = method,
            path = path,
            bodyBytes = bodyJson?.toByteArray(Charsets.UTF_8),
            contentType = if (bodyJson != null) "application/json; charset=utf-8" else null,
            headers = headers,
            authenticated = authenticated,
            triggerUnauthorizedHandler = triggerUnauthorizedHandler,
            readTimeoutOverrideMs = readTimeoutOverrideMs,
        )
        return raw.bodyText
    }

    suspend fun requestRaw(
        method: String,
        path: String,
        bodyBytes: ByteArray? = null,
        contentType: String? = null,
        headers: Map<String, String> = emptyMap(),
        authenticated: Boolean = true,
        triggerUnauthorizedHandler: Boolean = true,
        readTimeoutOverrideMs: Int? = null,
        accept304: Boolean = false,
    ): AsdaRawResponse = withContext(Dispatchers.IO) {
        val conn = (URL(buildUrl(path)).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = connectTimeoutMs
            readTimeout = readTimeoutOverrideMs ?: readTimeoutMs
            useCaches = false
            setRequestProperty("Accept", "application/json")
            if (authenticated) {
                val tok = tokenProvider()?.trim().orEmpty()
                if (tok.isNotEmpty()) {
                    setRequestProperty("Authorization", "Bearer $tok")
                }
            }
            for ((k, v) in headers) {
                setRequestProperty(k, v)
            }
            if (bodyBytes != null) {
                doOutput = true
                if (!contentType.isNullOrBlank()) {
                    setRequestProperty("Content-Type", contentType)
                }
                outputStream.use { it.write(bodyBytes) }
            }
        }
        try {
            val status = conn.responseCode
            val stream = if (status in 200..299) conn.inputStream else conn.errorStream
            val bytes = stream?.use { it.readBytes() } ?: ByteArray(0)
            val respHeaders = conn.headerFields ?: emptyMap()

            if (accept304 && status == 304) {
                return@withContext AsdaRawResponse(status, bytes, respHeaders)
            }
            if (status == 401) {
                if (triggerUnauthorizedHandler) {
                    onUnauthorized?.invoke()
                }
                val parsed = runCatching { json.decodeFromString<AsdaErrorEnvelope>(String(bytes, Charsets.UTF_8)) }.getOrNull()
                val msg = parsed?.error?.takeIf { it.isNotBlank() } ?: "Unauthorized (401)"
                throw AsdaHttpException(401, parsed?.code?.ifBlank { "unauthorized" } ?: "unauthorized", msg)
            }
            if (status !in 200..299) {
                val text = String(bytes, Charsets.UTF_8)
                val parsed = runCatching { json.decodeFromString<AsdaErrorEnvelope>(text) }.getOrNull()
                val msg = parsed?.error?.takeIf { it.isNotBlank() }
                    ?: text.trim().takeIf { it.isNotBlank() }
                    ?: "Server returned HTTP $status"
                throw AsdaHttpException(status, parsed?.code?.ifBlank { "server_error" } ?: "server_error", msg)
            }
            AsdaRawResponse(status, bytes, respHeaders)
        } finally {
            conn.disconnect()
        }
    }

    suspend inline fun <reified T> requestIfModified(
        path: String,
        etag: String?,
    ): AsdaConditionalResult<T> {
        val hdrs = if (!etag.isNullOrBlank()) mapOf("If-None-Match" to etag) else emptyMap()
        val raw = requestRaw("GET", path, headers = hdrs, accept304 = true)
        val newEtag = raw.header("ETag") ?: etag
        if (raw.statusCode == 304) {
            return AsdaConditionalResult(value = null, etag = newEtag, notModified = true)
        }
        val decoded = json.decodeFromString<T>(raw.bodyText)
        return AsdaConditionalResult(value = decoded, etag = newEtag, notModified = false)
    }
}
