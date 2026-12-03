package com.petrox.petrox_app

import android.content.Context
import android.telephony.SmsManager
import org.json.JSONArray
import org.json.JSONObject

/** Stores only receipt metadata. Phone numbers and message bodies are never persisted. */
object SmsStore {
    private const val PREFS = "sms_receipts_v1"
    private const val RECORDS = "records"
    private const val LATEST = "latest"
    private const val MAX_RECORDS = 50

    @Synchronized
    fun get(context: Context, id: String): SmsState? = PetroXMessageStore.get(context).sms(id) ?: read(context)[id]

    @Synchronized
    fun latest(context: Context): SmsState? {
        val id = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(LATEST, null)
        return id?.let { get(context,it) }
    }

    @Synchronized
    fun create(context: Context, state: SmsState): SmsState {
        get(context,state.id)?.let { return it }
        PetroXMessageStore.get(context).saveSms(state)
        val records = read(context)
        records[state.id]?.let { return it }
        records[state.id] = state
        write(context, records, state.id)
        return state
    }

    @Synchronized
    fun update(context: Context, id: String, transform: (SmsState) -> SmsState): SmsState? {
        val records = read(context)
        val existing = get(context,id) ?: return null
        val changed = transform(existing)
        PetroXMessageStore.get(context).saveSms(changed)
        records[id] = changed
        // Late receipts for older messages must not replace the latest operation.
        val latest = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(LATEST, id)
        write(context, records, latest ?: id)
        return changed
    }

    fun toMap(state: SmsState, now: Long = System.currentTimeMillis()): Map<String, Any> {
        val status = state.status(now)
        val failedCode = state.sentCodes.firstOrNull { it != SmsState.PENDING && it != SmsState.OK }
        val description = when (status) {
            "failed" -> (state.submissionFailure ?: errorMessage(failedCode ?: SmsManager.RESULT_ERROR_GENERIC_FAILURE)) +
                if (state.sentParts > 0) " أُرسل ${state.sentParts} من ${state.parts} أجزاء؛ تحقق قبل إعادة الإرسال." else ""
            "delivered" -> "أكدت الشبكة وصول جميع أجزاء الرسالة إلى جهاز المستلم."
            "sent" -> when (state.deliveryStatus()) {
                "failed" -> "أكد Android إرسال جميع الأجزاء، لكن الشبكة أبلغت تعذر وصول ${state.failedDeliveryParts} من ${state.parts} أجزاء. تحقق قبل إعادة الإرسال."
                "unknown" -> "أكد Android إرسال جميع الأجزاء، لكن تقرير الوصول لا يؤكد استلام الطرف الآخر."
                else -> "أكد Android إرسال جميع الأجزاء. هذا لا يعني أن المستلم استلم الرسالة."
            }
            "sending" -> "تم تأكيد إرسال ${state.sentParts} من ${state.parts} أجزاء."
            "unknown" -> "لم يصل تأكيد إرسال كامل خلال دقيقتين. النتيجة غير معروفة؛ تحقق قبل إعادة الإرسال."
            else -> "قَبِل Android طلب الإرسال؛ جارٍ انتظار النتيجة الفعلية."
        }
        return mapOf(
            "id" to state.id,
            "status" to status,
            "parts" to state.parts,
            "sentParts" to state.sentParts,
            "deliveredParts" to state.deliveredParts,
            "deliveryStatus" to state.deliveryStatus(),
            "failedDeliveryParts" to state.failedDeliveryParts,
            "message" to description,
            "createdAt" to state.createdAt,
        )
    }

    fun errorMessage(code: Int): String = when (code) {
        SmsManager.RESULT_ERROR_RADIO_OFF -> "تعذر الإرسال: الاتصال الخلوي مغلق. أوقف وضع الطيران ثم تحقق من النتيجة."
        SmsManager.RESULT_ERROR_NO_SERVICE -> "تعذر الإرسال: لا توجد خدمة شبكة للشريحة المختارة."
        SmsManager.RESULT_ERROR_NULL_PDU -> "تعذر تكوين الرسالة لدى نظام Android."
        SmsManager.RESULT_ERROR_LIMIT_EXCEEDED -> "أوقف Android الإرسال بسبب حد الرسائل. حاول لاحقاً بعد التحقق من النتيجة."
        SmsManager.RESULT_ERROR_FDN_CHECK_FAILURE -> "رفضت الشريحة الرقم بسبب إعدادات الأرقام الثابتة FDN."
        SmsManager.RESULT_ERROR_SHORT_CODE_NOT_ALLOWED,
        SmsManager.RESULT_ERROR_SHORT_CODE_NEVER_ALLOWED -> "رفض Android الإرسال إلى هذا الرقم القصير."
        SmsManager.RESULT_RADIO_NOT_AVAILABLE -> "المودم الخلوي غير متاح حالياً."
        SmsManager.RESULT_NETWORK_REJECT -> "رفضت الشبكة إرسال الرسالة. تحقق من رصيد الشريحة وخدمتها."
        SmsManager.RESULT_INVALID_ARGUMENTS -> "رفض النظام بيانات الإرسال."
        SmsManager.RESULT_INVALID_STATE -> "الشريحة أو الشبكة ليست في حالة تسمح بالإرسال."
        SmsManager.RESULT_NO_MEMORY -> "لا توجد ذاكرة كافية لدى النظام لإرسال الرسالة."
        SmsManager.RESULT_INVALID_SMS_FORMAT -> "تنسيق الرسالة غير صالح للشبكة."
        SmsManager.RESULT_SYSTEM_ERROR -> "حدث خطأ في خدمة الرسائل بالنظام."
        SmsManager.RESULT_MODEM_ERROR -> "حدث خطأ في المودم الخلوي."
        SmsManager.RESULT_NETWORK_ERROR -> "حدث خطأ في الشبكة أثناء الإرسال."
        SmsManager.RESULT_RIL_SIM_ABSENT -> "لا توجد شريحة SIM متاحة."
        SmsManager.RESULT_RIL_SIM_BUSY -> "الشريحة مشغولة حالياً. تحقق من النتيجة قبل إعادة المحاولة."
        SmsManager.RESULT_RIL_SIM_ERROR,
        SmsManager.RESULT_RIL_INVALID_SIM_STATE -> "حدث خطأ في شريحة SIM أو أن حالتها غير صالحة للإرسال."
        SmsManager.RESULT_RIL_NETWORK_NOT_READY,
        SmsManager.RESULT_RIL_NO_NETWORK_FOUND -> "الشبكة غير جاهزة أو لا توجد تغطية للشريحة."
        SmsManager.RESULT_OPERATION_NOT_ALLOWED -> "الإرسال غير مسموح لهذه الشريحة أو لهذا الاشتراك."
        else -> "تعذر إرسال جزء من الرسالة (رمز Android: $code). قد تكون أجزاء أخرى قد أُرسلت؛ تحقق قبل إعادة الإرسال."
    }

    private fun read(context: Context): LinkedHashMap<String, SmsState> {
        val result = linkedMapOf<String, SmsState>()
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(RECORDS, "[]")
        try {
            val items = JSONArray(raw)
            for (index in 0 until items.length()) {
                val item = items.getJSONObject(index)
                val parts = item.getInt("parts")
                if (parts !in 1..100) continue
                val sent = item.getJSONArray("sent")
                val delivered = item.getJSONArray("delivered")
                if (sent.length() != parts || delivered.length() != parts) continue
                val state = SmsState(
                    id = item.getString("id"),
                    createdAt = item.getLong("createdAt"),
                    parts = parts,
                    sentCodes = List(parts) { sent.getInt(it) },
                    deliveredCodes = List(parts) { delivered.getInt(it) },
                    submissionFailure = if (item.has("failure")) item.getString("failure") else null,
                )
                result[state.id] = state
            }
        } catch (_: Exception) {
            // Corrupt metadata is discarded; it must never cause a message to be resent.
        }
        return result
    }

    private fun write(context: Context, records: Map<String, SmsState>, latest: String) {
        val array = JSONArray()
        records.values.sortedBy { it.createdAt }.takeLast(MAX_RECORDS).forEach { state ->
            val item = JSONObject()
                .put("id", state.id)
                .put("createdAt", state.createdAt)
                .put("parts", state.parts)
                .put("sent", JSONArray(state.sentCodes))
                .put("delivered", JSONArray(state.deliveredCodes))
            state.submissionFailure?.let { item.put("failure", it) }
            array.put(item)
        }
        // Synchronous persistence is intentional: a manifest receiver can outlive the activity.
        check(context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString(RECORDS, array.toString()).putString(LATEST, latest).commit()) {
            "Could not persist SMS receipt metadata"
        }
    }
}

