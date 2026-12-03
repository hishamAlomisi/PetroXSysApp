package com.petrox.petrox_app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.app.Activity
import android.telephony.SmsMessage
import android.util.Log

/** Explicit PendingIntents invoke this receiver even when Flutter is no longer running. */
class SmsResultReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        if (action != ACTION_SENT && action != ACTION_DELIVERED) return
        val id = intent.getStringExtra(EXTRA_ID) ?: return
        val part = intent.getIntExtra(EXTRA_PART, -1)
        try {
            val code = if (action == ACTION_SENT) resultCode else deliveryCode(intent)
            val state = SmsStore.update(context, id) {
                if (action == ACTION_SENT) it.sent(part, code)
                else it.delivered(part, code)
            } ?: return
            Log.i("MessageAppSms", "SMS receipt event kind=${if (action == ACTION_SENT) "sent" else "delivery"} code=$code")
            SmsEvents.emit(SmsStore.toMap(state))
        } catch (_: Exception) {
            // No phone, body, PDU, or exception text is written to logs.
            Log.e("MessageAppSms", "Could not persist SMS receipt")
        }
    }

    private fun deliveryCode(intent: Intent): Int {
        // RESULT_OK only means that Android received a status report. The PDU
        // can still report permanent delivery failure, so inspect TP-status.
        if (resultCode != Activity.RESULT_OK) return SmsState.DELIVERY_UNKNOWN
        val pdu = intent.getByteArrayExtra("pdu") ?: return SmsState.DELIVERY_UNKNOWN
        val format = intent.getStringExtra("format") ?: return SmsState.DELIVERY_UNKNOWN
        // CDMA status uses a different encoding; do not invent a GSM interpretation.
        if (format != "3gpp") return SmsState.DELIVERY_UNKNOWN
        return try {
            val message = SmsMessage.createFromPdu(pdu, format) ?: return SmsState.DELIVERY_UNKNOWN
            if (!message.isStatusReportMessage) return SmsState.DELIVERY_UNKNOWN
            SmsState.gsmDeliveryCode(message.status)
        } catch (_: Exception) {
            SmsState.DELIVERY_UNKNOWN
        }
    }

    companion object {
        const val ACTION_SENT = "com.petrox.petrox_app.SMS_SENT"
        const val ACTION_DELIVERED = "com.petrox.petrox_app.SMS_DELIVERED"
        const val EXTRA_ID = "receipt_id"
        const val EXTRA_PART = "part_index"
    }
}

