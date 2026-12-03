package com.petrox.petrox_app

/** Pure state reduction: accepting an Android request is never a sent/delivered receipt. */
data class SmsState(
    val id: String,
    val createdAt: Long,
    val parts: Int,
    val sentCodes: List<Int>,
    val deliveredCodes: List<Int>,
    val submissionFailure: String? = null,
) {
    fun sent(part: Int, code: Int): SmsState {
        if (part !in 0 until parts || sentCodes[part] != PENDING) return this
        return copy(sentCodes = sentCodes.toMutableList().also { it[part] = code })
    }

    fun delivered(part: Int, code: Int): SmsState {
        if (part !in 0 until parts) return this
        // Temporary and unparseable reports may be followed by a final report.
        // A duplicate final report must not alter the original terminal result.
        if (deliveredCodes[part] == OK || deliveredCodes[part] in 64..127) return this
        return copy(deliveredCodes = deliveredCodes.toMutableList().also { it[part] = code })
    }

    val sentParts: Int get() = sentCodes.count { it == OK }
    val deliveredParts: Int get() = deliveredCodes.count { it == OK }
    val failedDeliveryParts: Int get() = deliveredCodes.count { it in 64..127 }

    fun deliveryStatus(): String = when {
        failedDeliveryParts > 0 -> "failed"
        deliveredParts == parts -> "delivered"
        deliveredCodes.any { it == DELIVERY_UNKNOWN || it == DELIVERY_UNCONFIRMED } -> "unknown"
        else -> "pending"
    }

    fun status(now: Long): String = when {
        sentCodes.any { it != PENDING && it != OK } -> "failed"
        deliveredParts == parts -> "delivered"
        sentParts == parts -> "sent"
        submissionFailure != null -> "failed"
        now - createdAt >= TIMEOUT_MS -> "unknown"
        sentCodes.any { it != PENDING } -> "sending"
        else -> "accepted"
    }

    companion object {
        const val PENDING = -10000
        const val DELIVERY_UNKNOWN = -10001
        const val DELIVERY_UNCONFIRMED = -10002
        const val OK = -1 // Activity.RESULT_OK, kept Android-independent for unit tests.
        const val TIMEOUT_MS = 120_000L

        /** TS 23.040: TP-status 1 is forwarded without confirmation, 2 is replaced. */
        fun gsmDeliveryCode(tpStatus: Int?): Int = when (tpStatus) {
            0 -> OK // Received by the destination SME.
            in 1..31 -> DELIVERY_UNCONFIRMED
            in 32..127 -> tpStatus!!
            else -> DELIVERY_UNKNOWN
        }

        fun pending(id: String, parts: Int, now: Long): SmsState = SmsState(
            id, now, parts, List(parts) { PENDING }, List(parts) { PENDING },
        )
    }
}

