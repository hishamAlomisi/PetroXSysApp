package com.petrox.petrox_app

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import android.util.Base64
import org.json.JSONObject
import java.io.File
import java.io.RandomAccessFile
import java.io.FileNotFoundException
import java.security.KeyStore
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.PrivateKey
import java.security.SecureRandom
import java.security.spec.MGF1ParameterSpec
import java.security.spec.X509EncodedKeySpec
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.OAEPParameterSpec
import javax.crypto.spec.PSource

/** Device-bound runtime secrets; plaintext is never written to disk or APK assets. */
data class RuntimeCredentials(val apiToken: String, val encryptionKey: String)

object RuntimeSecrets {
    private const val KEY_ALIAS = "messageapp.local.runtime.v1"
    private const val RSA_ALIAS = "messageapp.local.runtime.rsa.v2"
    private const val RSA_ALGORITHM = "RSA-OAEP-SHA256-MGF1-SHA1"
    private const val RSA_TRANSFORMATION = "RSA/ECB/OAEPWithSHA-256AndMGF1Padding"
    private const val RSA_BYTES = 256
    private const val RSA_MAX_PLAINTEXT = 190 // RSA2048, OAEP with SHA256.

    @Synchronized
    fun readOrCreate(context: Context): RuntimeCredentials {
        val folder = File(context.noBackupFilesDir, "whatsapp-runtime").also { check(it.mkdirs() || it.isDirectory) }
        // Both the UI and :whatsapp process may start together. A process-local
        // monitor would not protect key generation across the two processes.
        return RandomAccessFile(File(folder, "keys.lock"), "rw").use { file ->
            file.channel.lock().use locked@ {
                val keyStore = KeyStore.getInstance("AndroidKeyStore").also { it.load(null) }
                val rsaStore = AtomicFile(File(folder, "keys.rsa.enc.json"))
                val rsaBytes = readOptional(rsaStore)
                if (rsaBytes != null) {
                    // Once v2 is committed it is authoritative. Never fall back
                    // or rotate credentials after a missing key or corrupt file.
                    try {
                        return@locked readRsa(JSONObject(rsaBytes.toString(Charsets.UTF_8)), rsaKey(keyStore, false))
                    } finally { rsaBytes.fill(0) }
                }

                val store = AtomicFile(File(folder, "keys.enc.json"))
                val sealedBytes = readOptional(store)
                try {
                    val existing = sealedBytes != null
                    check(existing || !hasVaultState(folder)) { "Saved WhatsApp runtime secrets are missing" }
                    val sealed = sealedBytes?.let { JSONObject(it.toString(Charsets.UTF_8)) }
                    if (sealed != null) validateAesEnvelope(sealed)
                    val key = if (keyStore.containsAlias(KEY_ALIAS)) {
                        keyStore.getKey(KEY_ALIAS, null) as SecretKey
                    } else {
                        // Existing data must keep its original key and identity.
                        check(!existing) { "Runtime encryption key is unavailable" }
                        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
                        generator.init(KeyGenParameterSpec.Builder(KEY_ALIAS,
                            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                            .setKeySize(256).build())
                        generator.generateKey()
                    }
                    check(key.algorithm == KeyProperties.KEY_ALGORITHM_AES)
                    val info = SecretKeyFactory.getInstance("AES", "AndroidKeyStore")
                        .getKeySpec(key, KeyInfo::class.java) as KeyInfo
                    if (info.purposes and KeyProperties.PURPOSE_DECRYPT == 0) {
                        // Some Android 9 emulators retain only the first requested
                        // purpose. Recover only this proven incompatibility on an
                        // unlinked installation; preserve the v1 file and alias.
                        check(!hasVaultState(folder)) { "Saved WhatsApp session cannot use its encryption key" }
                        return@locked createRsa(rsaStore, keyStore)
                    }
                    if (sealed != null) readAes(sealed, key) else createAes(store, key)
                } finally { sealedBytes?.fill(0) }
            }
        }
    }

    private fun hasVaultState(folder: File) =
        File(folder, "data/state.enc.json").exists() || File(folder, "data/state.enc.json.tmp").exists()

    private fun readOptional(store: AtomicFile): ByteArray? = try {
        // openRead recovers AtomicFile's legacy .bak after a crash.
        store.openRead().use { input ->
            input.readBytes().also { check(it.isNotEmpty() && it.size <= 4096) { "Invalid runtime secret envelope" } }
        }
    } catch (error: FileNotFoundException) {
        if (store.baseFile.exists() || File(store.baseFile.path + ".bak").exists() ||
            File(store.baseFile.path + ".new").exists()) throw error
        null
    }

    private fun validateAesEnvelope(sealed: JSONObject) {
        check(sealed.getInt("version") == 1)
        val iv = Base64.decode(sealed.getString("iv"), Base64.NO_WRAP)
        val ciphertext = Base64.decode(sealed.getString("ciphertext"), Base64.NO_WRAP)
        try { check(iv.size == 12 && ciphertext.size in 17..1024) }
        finally { iv.fill(0); ciphertext.fill(0) }
    }

    private fun readAes(sealed: JSONObject, key: SecretKey): RuntimeCredentials {
        validateAesEnvelope(sealed)
        val iv = Base64.decode(sealed.getString("iv"), Base64.NO_WRAP)
        val ciphertext = Base64.decode(sealed.getString("ciphertext"), Base64.NO_WRAP)
        var plaintext: ByteArray? = null
        try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
            cipher.updateAAD(KEY_ALIAS.toByteArray(Charsets.UTF_8))
            plaintext = cipher.doFinal(ciphertext)
            return parseCredentials(plaintext)
        } finally { plaintext?.fill(0); iv.fill(0); ciphertext.fill(0) }
    }

    private fun createAes(store: AtomicFile, key: SecretKey): RuntimeCredentials {
        val credentials = newCredentials()
        val plaintext = encodeCredentials(credentials)
        var ciphertext: ByteArray? = null
        try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key)
            cipher.updateAAD(KEY_ALIAS.toByteArray(Charsets.UTF_8))
            ciphertext = cipher.doFinal(plaintext)
            val sealed = JSONObject().put("version", 1)
                .put("iv", Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
                .put("ciphertext", Base64.encodeToString(ciphertext, Base64.NO_WRAP))
            // Do not commit credentials that this device cannot read back.
            check(readAes(sealed, key) == credentials)
            writeEnvelope(store, sealed)
            return credentials
        } finally { plaintext.fill(0); ciphertext?.fill(0) }
    }

    private fun rsaKey(keyStore: KeyStore, create: Boolean): PrivateKey {
        if (!keyStore.containsAlias(RSA_ALIAS)) {
            check(create) { "Runtime RSA encryption key is unavailable" }
            val generator = KeyPairGenerator.getInstance("RSA", "AndroidKeyStore")
            // Encryption uses the public key in software. The private key needs
            // only DECRYPT, avoiding the emulator's multiple-purpose defect.
            generator.initialize(KeyGenParameterSpec.Builder(RSA_ALIAS, KeyProperties.PURPOSE_DECRYPT)
                .setKeySize(2048)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_RSA_OAEP)
                .setDigests(KeyProperties.DIGEST_SHA256).build())
            generator.generateKeyPair()
        }
        val key = keyStore.getKey(RSA_ALIAS, null) as PrivateKey
        check(key.algorithm == "RSA")
        val info = KeyFactory.getInstance("RSA", "AndroidKeyStore")
            .getKeySpec(key, KeyInfo::class.java)
        check(info.keySize == 2048 && info.purposes and KeyProperties.PURPOSE_DECRYPT != 0)
        check(info.encryptionPaddings.contains(KeyProperties.ENCRYPTION_PADDING_RSA_OAEP))
        check(info.digests.contains(KeyProperties.DIGEST_SHA256))
        return key
    }

    private fun oaepParameters() = OAEPParameterSpec("SHA-256", "MGF1", MGF1ParameterSpec.SHA1, PSource.PSpecified.DEFAULT)

    private fun readRsa(sealed: JSONObject, key: PrivateKey): RuntimeCredentials {
        check(sealed.getInt("version") == 2 && sealed.getString("algorithm") == RSA_ALGORITHM)
        val ciphertext = Base64.decode(sealed.getString("ciphertext"), Base64.NO_WRAP)
        var plaintext: ByteArray? = null
        try {
            check(ciphertext.size == RSA_BYTES)
            val cipher = Cipher.getInstance(RSA_TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, key, oaepParameters())
            plaintext = cipher.doFinal(ciphertext)
            check(plaintext.size <= RSA_MAX_PLAINTEXT)
            return parseCredentials(plaintext)
        } finally { plaintext?.fill(0); ciphertext.fill(0) }
    }

    private fun createRsa(store: AtomicFile, keyStore: KeyStore): RuntimeCredentials {
        val privateKey = rsaKey(keyStore, true)
        val publicKey = KeyFactory.getInstance("RSA").generatePublic(
            X509EncodedKeySpec(keyStore.getCertificate(RSA_ALIAS).publicKey.encoded))
        val credentials = newCredentials()
        val plaintext = encodeCredentials(credentials)
        var ciphertext: ByteArray? = null
        try {
            check(plaintext.size <= RSA_MAX_PLAINTEXT)
            val cipher = Cipher.getInstance(RSA_TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, publicKey, oaepParameters())
            ciphertext = cipher.doFinal(plaintext)
            val sealed = JSONObject().put("version", 2).put("algorithm", RSA_ALGORITHM)
                .put("ciphertext", Base64.encodeToString(ciphertext, Base64.NO_WRAP))
            check(readRsa(sealed, privateKey) == credentials)
            writeEnvelope(store, sealed)
            return credentials
        } finally { plaintext.fill(0); ciphertext?.fill(0) }
    }

    private fun newCredentials(): RuntimeCredentials {
        val random = SecureRandom()
        val token = ByteArray(32)
        val encryption = ByteArray(32)
        try {
            random.nextBytes(token); random.nextBytes(encryption)
            return RuntimeCredentials(
                Base64.encodeToString(token, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP),
                Base64.encodeToString(encryption, Base64.NO_WRAP),
            )
        } finally { token.fill(0); encryption.fill(0) }
    }

    private fun encodeCredentials(credentials: RuntimeCredentials) = JSONObject()
        .put("apiToken", credentials.apiToken).put("encryptionKey", credentials.encryptionKey)
        .toString().toByteArray(Charsets.UTF_8)

    private fun parseCredentials(plaintext: ByteArray): RuntimeCredentials {
        val data = JSONObject(plaintext.toString(Charsets.UTF_8))
        val credentials = RuntimeCredentials(data.getString("apiToken"), data.getString("encryptionKey"))
        check(Regex("[A-Za-z0-9_-]{43}").matches(credentials.apiToken))
        check(Regex("[A-Za-z0-9+/]{43}=").matches(credentials.encryptionKey))
        val decoded = Base64.decode(credentials.encryptionKey, Base64.NO_WRAP)
        try { check(decoded.size == 32) } finally { decoded.fill(0) }
        return credentials
    }

    private fun writeEnvelope(store: AtomicFile, sealed: JSONObject) {
        val bytes = sealed.toString().toByteArray(Charsets.UTF_8)
        try {
            val output = store.startWrite()
            try { output.write(bytes); store.finishWrite(output) }
            catch (error: Exception) { store.failWrite(output); throw error }
        } finally { bytes.fill(0) }
    }
}

