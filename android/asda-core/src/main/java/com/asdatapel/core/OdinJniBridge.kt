package com.asdatapel.core

import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

/**
 * Shared JSON-over-JNI serialization helper for Odin native cores.
 */
object OdinJniBridge {
    val json: Json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    }

    inline fun <reified Req, reified Resp> callJson(
        request: Req,
        invoke: (String) -> String,
    ): Resp {
        val rawIn = json.encodeToString(request)
        val rawOut = invoke(rawIn)
        return json.decodeFromString(rawOut)
    }
}
