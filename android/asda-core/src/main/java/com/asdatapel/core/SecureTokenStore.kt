package com.asdatapel.core

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Pure AES-256-GCM helper used by [SecureTokenStore] and testable on the JVM.
 */
object AesGcmCodec {
    private const val TRANSFORMATION = "AES/GCM/NoPadding"
    private const val IV_LEN = 12
    private const val TAG_BITS = 128

    fun encrypt(plaintext: ByteArray, key: SecretKey): ByteArray {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key)
        val iv = cipher.iv
        val ciphertext = cipher.doFinal(plaintext)
        return ByteArray(iv.size + ciphertext.size).apply {
            System.arraycopy(iv, 0, this, 0, iv.size)
            System.arraycopy(ciphertext, 0, this, iv.size, ciphertext.size)
        }
    }

    fun decrypt(blob: ByteArray, key: SecretKey): ByteArray {
        require(blob.size > IV_LEN) { "Ciphertext too short" }
        val iv = blob.copyOfRange(0, IV_LEN)
        val ciphertext = blob.copyOfRange(IV_LEN, blob.size)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BITS, iv))
        return cipher.doFinal(ciphertext)
    }
}

/**
 * Hardware-backed Android Keystore AES-256-GCM token storage.
 * Supports silent one-time migration from legacy plaintext SharedPreferences keys,
 * removing the legacy plaintext entry immediately after encryption succeeds.
 */
class SecureTokenStore(
    private val context: Context,
    private val serviceName: String,
) {
    private val keyAlias = "asda_secure_token_$serviceName"
    private val prefs = context.getSharedPreferences("asda_secure_$serviceName", Context.MODE_PRIVATE)

    private fun getOrCreateKey(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(keyAlias, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        val spec = KeyGenParameterSpec.Builder(
            keyAlias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        gen.init(spec)
        return gen.generateKey()
    }

    fun read(account: String): String? {
        val encoded = prefs.getString(account, null) ?: return null
        return runCatching {
            val blob = Base64.decode(encoded, Base64.NO_WRAP)
            String(AesGcmCodec.decrypt(blob, getOrCreateKey()), Charsets.UTF_8)
        }.getOrElse {
            // Corrupted or invalidated keystore entry; clear so the user can sign in cleanly.
            prefs.edit().remove(account).apply()
            null
        }
    }

    fun save(account: String, value: String) {
        val trimmed = value.trim()
        if (trimmed.isEmpty()) {
            delete(account)
            return
        }
        val blob = AesGcmCodec.encrypt(trimmed.toByteArray(Charsets.UTF_8), getOrCreateKey())
        val encoded = Base64.encodeToString(blob, Base64.NO_WRAP)
        prefs.edit().putString(account, encoded).apply()
    }

    fun delete(account: String) {
        prefs.edit().remove(account).apply()
    }

    /**
     * Reads [account] from encrypted storage. If absent and [legacyPrefsName]/[legacyKey]
     * holds a plaintext token, encrypts it into Keystore-backed storage and deletes the
     * legacy plaintext entry immediately.
     */
    fun readOrMigrate(account: String, legacyPrefsName: String, legacyKey: String): String? {
        val legacyPrefs = context.getSharedPreferences(legacyPrefsName, Context.MODE_PRIVATE)
        val existing = read(account)
        if (!existing.isNullOrEmpty()) {
            if (legacyPrefs.contains(legacyKey)) {
                legacyPrefs.edit().remove(legacyKey).apply()
            }
            return existing
        }
        val legacy = legacyPrefs.getString(legacyKey, null)?.trim().orEmpty()
        if (legacy.isNotEmpty()) {
            runCatching { save(account, legacy) }.onSuccess {
                legacyPrefs.edit().remove(legacyKey).apply()
            }
            return legacy
        }
        if (legacyPrefs.contains(legacyKey)) {
            legacyPrefs.edit().remove(legacyKey).apply()
        }
        return null
    }
}
