package com.petrox.petrox_app

/** Only application-authored messages may cross into the provider UI. */
open class ProviderOperationException(message: String) : IllegalArgumentException(message)

internal fun providerRequire(condition: Boolean, message: () -> String) {
    if (!condition) throw ProviderOperationException(message())
}

object ProviderErrors {
    fun message(error: Exception, fallback: String): String =
        if (error is ProviderOperationException) error.message ?: fallback else fallback
}

