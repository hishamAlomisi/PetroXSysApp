package com.petrox.petrox_app

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

class LoginCredentialStore(context: Context, messenger: BinaryMessenger) {
    private val vault = LoginCredentialVault(context)
    private val channel = MethodChannel(messenger, "petrox/login_credentials")

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "read" -> result.success(vault.read())
                    "write" -> {
                        vault.write(call.arguments as? Map<*, *> ?: error("Missing credentials"))
                        result.success(null)
                    }
                    "clear" -> { vault.clear(); result.success(null) }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                // Errors must never include credentials or cryptographic details.
                result.error("credential_storage", "تعذر الوصول إلى بيانات الدخول المحفوظة.", null)
            }
        }
    }

    fun dispose() = channel.setMethodCallHandler(null)
}
