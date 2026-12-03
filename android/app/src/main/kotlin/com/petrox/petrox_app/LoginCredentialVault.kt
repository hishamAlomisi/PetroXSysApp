package com.petrox.petrox_app

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import org.json.JSONObject

/** Uses a non-exportable device key and authenticated encryption. */
class LoginCredentialVault(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences("petrox_login_credentials", Context.MODE_PRIVATE)

    @Synchronized fun read(): Map<String, String>? {
        val raw = prefs.getString("credentials", null) ?: return null
        val encrypted = JSONObject(raw)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(false), GCMParameterSpec(128, Base64.decode(encrypted.getString("iv"), Base64.NO_WRAP)))
        cipher.updateAAD(ALIAS.toByteArray(Charsets.UTF_8))
        val bytes = cipher.doFinal(Base64.decode(encrypted.getString("data"), Base64.NO_WRAP))
        val data = JSONObject(bytes.toString(Charsets.UTF_8))
        return listOf("apiUrl", "userName", "password").associateWith { data.getString(it) }
    }

    @Synchronized fun write(values: Map<*, *>) {
        val data = JSONObject()
        for (name in listOf("apiUrl", "userName", "password")) {
            val value = values[name] as? String ?: error("Missing credential field")
            require(value.isNotEmpty()) { "Empty credential field" }
            data.put(name, value)
        }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key(true))
        cipher.updateAAD(ALIAS.toByteArray(Charsets.UTF_8))
        val bytes = cipher.doFinal(data.toString().toByteArray(Charsets.UTF_8))
        val encrypted = JSONObject()
            .put("iv", Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
            .put("data", Base64.encodeToString(bytes, Base64.NO_WRAP))
        check(prefs.edit().putString("credentials", encrypted.toString()).commit())
    }

    @Synchronized fun clear() { check(prefs.edit().remove("credentials").commit()) }

    private fun key(create: Boolean): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (store.containsAlias(ALIAS)) return store.getKey(ALIAS, null) as SecretKey
        check(create) { "Credential key unavailable" }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build())
        }.generateKey()
    }

    companion object { private const val ALIAS = "petrox.login.credentials.v1" }
}
