package com.dyutidb.dyuti_db

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import java.io.File
import java.security.KeyStore
import java.security.SecureRandom
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/**
 * DyutiDbPlugin
 *
 * Native Android security & storage bridge backed by AndroidKeyStore and
 * javax.crypto AES-256-GCM. Keys remain isolated inside AndroidKeyStore and
 * are never logged or exported.
 */
class DyutiDbPlugin : FlutterPlugin, MethodCallHandler {

    private lateinit var channel: MethodChannel
    private lateinit var applicationContext: Context
    private val executor: ExecutorService = Executors.newCachedThreadPool()
    private var mainHandler: Handler? = null
    private val secureRandom = SecureRandom()

    companion object {
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val AES_GCM_TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_TAG_BITS = 128
        private const val GCM_TAG_BYTES = 16
        private const val GCM_NONCE_BYTES = 12
        private const val PBKDF2_SALT_BYTES = 16
        private const val PBKDF2_ALGORITHM = "PBKDF2WithHmacSHA256"
    }

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        applicationContext = flutterPluginBinding.applicationContext
        mainHandler = Handler(Looper.getMainLooper())
        channel = MethodChannel(flutterPluginBinding.binaryMessenger, "dyuti_db")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        executor.shutdown()
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "getPlatformVersion" -> {
                result.success("Android ${Build.VERSION.RELEASE}")
            }
            "getDefaultStorageDirectory" -> {
                try {
                    val dir = File(applicationContext.filesDir, "dyuti_db")
                    if (!dir.exists()) {
                        dir.mkdirs()
                    }
                    result.success(dir.absolutePath)
                } catch (e: Exception) {
                    result.error("STORAGE_ERROR", "Failed to resolve application storage directory.", null)
                }
            }
            "generateKey" -> runAsync(result) {
                val alias = call.argument<String>("keyAlias")
                    ?: throw PluginError("ENCRYPTION_FAILED", "Missing keyAlias argument.")
                generateKeyStoreKey(alias)
                null
            }
            "keyExists" -> runAsync(result) {
                val alias = call.argument<String>("keyAlias")
                    ?: throw PluginError("ENCRYPTION_FAILED", "Missing keyAlias argument.")
                keyStoreContains(alias)
            }
            "deleteKey" -> runAsync(result) {
                val alias = call.argument<String>("keyAlias")
                    ?: throw PluginError("ENCRYPTION_FAILED", "Missing keyAlias argument.")
                deleteKeyStoreKey(alias)
                null
            }
            "encrypt" -> runAsync(result) {
                val alias = call.argument<String>("keyAlias")
                    ?: throw PluginError("ENCRYPTION_FAILED", "Missing keyAlias argument.")
                val plaintext = call.argument<ByteArray>("plaintext")
                    ?: throw PluginError("ENCRYPTION_FAILED", "Missing plaintext argument.")
                val aad = call.argument<ByteArray>("aad") ?: ByteArray(0)
                encryptWithKeyStore(alias, plaintext, aad)
            }
            "decrypt" -> runAsync(result) {
                val alias = call.argument<String>("keyAlias")
                    ?: throw PluginError("DECRYPTION_FAILED", "Missing keyAlias argument.")
                val nonce = call.argument<ByteArray>("nonce")
                    ?: throw PluginError("DECRYPTION_FAILED", "Missing nonce argument.")
                val ciphertext = call.argument<ByteArray>("ciphertext")
                    ?: throw PluginError("DECRYPTION_FAILED", "Missing ciphertext argument.")
                val tag = call.argument<ByteArray>("tag")
                    ?: throw PluginError("DECRYPTION_FAILED", "Missing tag argument.")
                val aad = call.argument<ByteArray>("aad") ?: ByteArray(0)
                decryptWithKeyStore(alias, nonce, ciphertext, tag, aad)
            }
            "encryptWithPassphrase" -> runAsync(result) {
                val passphrase = call.argument<String>("passphrase")
                    ?: throw PluginError("ENCRYPTION_FAILED", "Missing passphrase argument.")
                val plaintext = call.argument<ByteArray>("plaintext")
                    ?: throw PluginError("ENCRYPTION_FAILED", "Missing plaintext argument.")
                val aad = call.argument<ByteArray>("aad") ?: ByteArray(0)
                val iterations = call.argument<Int>("iterations") ?: 120000
                encryptWithPassphraseInternal(passphrase, plaintext, aad, iterations)
            }
            "decryptWithPassphrase" -> runAsync(result) {
                val passphrase = call.argument<String>("passphrase")
                    ?: throw PluginError("DECRYPTION_FAILED", "Missing passphrase argument.")
                val salt = call.argument<ByteArray>("salt")
                    ?: throw PluginError("DECRYPTION_FAILED", "Missing salt argument.")
                val iterations = call.argument<Int>("iterations") ?: 120000
                val nonce = call.argument<ByteArray>("nonce")
                    ?: throw PluginError("DECRYPTION_FAILED", "Missing nonce argument.")
                val ciphertext = call.argument<ByteArray>("ciphertext")
                    ?: throw PluginError("DECRYPTION_FAILED", "Missing ciphertext argument.")
                val tag = call.argument<ByteArray>("tag")
                    ?: throw PluginError("DECRYPTION_FAILED", "Missing tag argument.")
                val aad = call.argument<ByteArray>("aad") ?: ByteArray(0)
                decryptWithPassphraseInternal(passphrase, salt, iterations, nonce, ciphertext, tag, aad)
            }
            else -> result.notImplemented()
        }
    }

    private fun runAsync(result: Result, block: () -> Any?) {
        val handler = mainHandler ?: Handler(Looper.getMainLooper()).also { mainHandler = it }
        executor.execute {
            try {
                val value = block()
                handler.post { result.success(value) }
            } catch (e: PluginError) {
                handler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                handler.post { result.error("ENCRYPTION_FAILED", "Unexpected native security error.", null) }
            }
        }
    }

    private fun loadKeyStore(): KeyStore {
        return KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
    }

    private fun keyStoreContains(alias: String): Boolean {
        return loadKeyStore().containsAlias(alias)
    }

    private fun generateKeyStoreKey(alias: String) {
        val keyGenerator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        val spec = KeyGenParameterSpec.Builder(
            alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .build()
        keyGenerator.init(spec)
        keyGenerator.generateKey()
    }

    private fun deleteKeyStoreKey(alias: String) {
        val ks = loadKeyStore()
        if (ks.containsAlias(alias)) {
            ks.deleteEntry(alias)
        }
    }

    private fun getKeyStoreKey(alias: String): SecretKey {
        val ks = loadKeyStore()
        val entry = ks.getEntry(alias, null) as? KeyStore.SecretKeyEntry
            ?: throw PluginError("KEY_NOT_FOUND", "Key alias not found in AndroidKeyStore.")
        return entry.secretKey
    }

    private fun encryptWithKeyStore(alias: String, plaintext: ByteArray, aad: ByteArray): Map<String, Any> {
        val secretKey = getKeyStoreKey(alias)
        val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, secretKey)
        if (aad.isNotEmpty()) {
            cipher.updateAAD(aad)
        }
        val combined = cipher.doFinal(plaintext)
        if (combined.size < GCM_TAG_BYTES) {
            throw PluginError("ENCRYPTION_FAILED", "Invalid AES-GCM output length.")
        }
        val ctLen = combined.size - GCM_TAG_BYTES
        val ciphertext = combined.copyOfRange(0, ctLen)
        val tag = combined.copyOfRange(ctLen, combined.size)
        return mapOf(
            "nonce" to cipher.iv,
            "ciphertext" to ciphertext,
            "tag" to tag
        )
    }

    private fun decryptWithKeyStore(
        alias: String,
        nonce: ByteArray,
        ciphertext: ByteArray,
        tag: ByteArray,
        aad: ByteArray
    ): ByteArray {
        if (nonce.size != GCM_NONCE_BYTES || tag.size != GCM_TAG_BYTES) {
            throw PluginError("DECRYPTION_FAILED", "Invalid AES-GCM nonce or tag size.")
        }
        val secretKey = getKeyStoreKey(alias)
        val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, secretKey, GCMParameterSpec(GCM_TAG_BITS, nonce))
        if (aad.isNotEmpty()) {
            cipher.updateAAD(aad)
        }
        val combined = ByteArray(ciphertext.size + tag.size)
        System.arraycopy(ciphertext, 0, combined, 0, ciphertext.size)
        System.arraycopy(tag, 0, combined, ciphertext.size, tag.size)
        return try {
            cipher.doFinal(combined)
        } catch (e: AEADBadTagException) {
            throw PluginError("AUTHENTICATION_FAILED", "AES-GCM authentication tag verification failed.")
        } catch (e: Exception) {
            throw PluginError("DECRYPTION_FAILED", "Failed to decrypt AES-GCM payload.")
        }
    }

    private fun deriveKeyFromPassphrase(passphrase: String, salt: ByteArray, iterations: Int): ByteArray {
        val factory = SecretKeyFactory.getInstance(PBKDF2_ALGORITHM)
        val chars = passphrase.toCharArray()
        val spec = PBEKeySpec(chars, salt, iterations, 256)
        return try {
            factory.generateSecret(spec).encoded
        } finally {
            chars.fill('\u0000')
            spec.clearPassword()
        }
    }

    private fun encryptWithPassphraseInternal(
        passphrase: String,
        plaintext: ByteArray,
        aad: ByteArray,
        iterations: Int
    ): Map<String, Any> {
        val salt = ByteArray(PBKDF2_SALT_BYTES).also { secureRandom.nextBytes(it) }
        val nonce = ByteArray(GCM_NONCE_BYTES).also { secureRandom.nextBytes(it) }
        val keyBytes = deriveKeyFromPassphrase(passphrase, salt, iterations)
        try {
            val keySpec = SecretKeySpec(keyBytes, "AES")
            val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, keySpec, GCMParameterSpec(GCM_TAG_BITS, nonce))
            if (aad.isNotEmpty()) {
                cipher.updateAAD(aad)
            }
            val combined = cipher.doFinal(plaintext)
            val ctLen = combined.size - GCM_TAG_BYTES
            return mapOf(
                "salt" to salt,
                "iterations" to iterations,
                "nonce" to nonce,
                "ciphertext" to combined.copyOfRange(0, ctLen),
                "tag" to combined.copyOfRange(ctLen, combined.size)
            )
        } finally {
            keyBytes.fill(0)
        }
    }

    private fun decryptWithPassphraseInternal(
        passphrase: String,
        salt: ByteArray,
        iterations: Int,
        nonce: ByteArray,
        ciphertext: ByteArray,
        tag: ByteArray,
        aad: ByteArray
    ): ByteArray {
        if (nonce.size != GCM_NONCE_BYTES || tag.size != GCM_TAG_BYTES) {
            throw PluginError("DECRYPTION_FAILED", "Invalid AES-GCM nonce or tag size.")
        }
        val keyBytes = deriveKeyFromPassphrase(passphrase, salt, iterations)
        try {
            val keySpec = SecretKeySpec(keyBytes, "AES")
            val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, keySpec, GCMParameterSpec(GCM_TAG_BITS, nonce))
            if (aad.isNotEmpty()) {
                cipher.updateAAD(aad)
            }
            val combined = ByteArray(ciphertext.size + tag.size)
            System.arraycopy(ciphertext, 0, combined, 0, ciphertext.size)
            System.arraycopy(tag, 0, combined, ciphertext.size, tag.size)
            return try {
                cipher.doFinal(combined)
            } catch (e: AEADBadTagException) {
                throw PluginError("AUTHENTICATION_FAILED", "Passphrase or ciphertext authentication failed.")
            } catch (e: Exception) {
                throw PluginError("DECRYPTION_FAILED", "Failed to decrypt portable export payload.")
            }
        } finally {
            keyBytes.fill(0)
        }
    }

    private class PluginError(val code: String, override val message: String) : Exception(message)
}
