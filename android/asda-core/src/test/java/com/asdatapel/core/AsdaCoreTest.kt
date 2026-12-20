package com.asdatapel.core

import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.Serializable
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetSocketAddress
import javax.crypto.KeyGenerator

class AsdaCoreTest {
    @Test
    fun aesGcmRoundTrip() {
        val gen = KeyGenerator.getInstance("AES").apply { init(256) }
        val key = gen.generateKey()
        val secret = "tabs_0123456789abcdef"
        val enc = AesGcmCodec.encrypt(secret.toByteArray(Charsets.UTF_8), key)
        val dec = String(AesGcmCodec.decrypt(enc, key), Charsets.UTF_8)
        assertEquals(secret, dec)
    }

    @Test
    fun httpClientBearer401AndConditionalEtag() = runTest {
        var sawAuth: String? = null
        var sawEtag: String? = null
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/api/v1/tabs/auth/me") { ex ->
            sawAuth = ex.requestHeaders.getFirst("Authorization")
            val body = """{"error":"expired","code":"unauthorized"}""".toByteArray()
            ex.sendResponseHeaders(401, body.size.toLong())
            ex.responseBody.use { it.write(body) }
        }
        server.createContext("/api/v1/tabs/trips/1") { ex ->
            sawEtag = ex.requestHeaders.getFirst("If-None-Match")
            ex.responseHeaders.add("ETag", "\"v7\"")
            ex.sendResponseHeaders(304, -1)
            ex.close()
        }
        server.createContext("/api/v1/tabs/push/devices") { ex ->
            val body = """{"ok":true}""".toByteArray()
            ex.sendResponseHeaders(200, body.size.toLong())
            ex.responseBody.use { it.write(body) }
        }
        server.start()
        try {
            val base = "http://127.0.0.1:${server.address.port}"
            var unauthorizedFired = false
            val client = AsdaHttpClient(
                baseUrlProvider = { base },
                tokenProvider = { "tabs_tok123" },
                onUnauthorized = { unauthorizedFired = true },
            )

            val auth = AsdaAuthClient(client, "tabs")
            val err = runCatching { auth.getMe() }.exceptionOrNull() as? AsdaHttpException
            assertEquals(401, err?.statusCode)
            assertEquals("expired", err?.message)
            assertEquals("Bearer tabs_tok123", sawAuth)
            assertTrue(unauthorizedFired)

            val cond = client.requestIfModified<AsdaOKResponse>("/api/v1/tabs/trips/1", "\"v7\"")
            assertEquals("\"v7\"", sawEtag)
            assertTrue(cond.notModified)
            assertEquals("\"v7\"", cond.etag)

            val push = AsdaPushClient(client, "tabs")
            push.registerDevice("fcm_token_xyz", "Pixel")
        } finally {
            server.stop(0)
        }
    }

    @Serializable
    private data class Echo(val msg: String)

    @Test
    fun odinJniBridgeRoundTrip() {
        val out: Echo = OdinJniBridge.callJson(Echo("hi")) { it }
        assertEquals(Echo("hi"), out)
    }
}
