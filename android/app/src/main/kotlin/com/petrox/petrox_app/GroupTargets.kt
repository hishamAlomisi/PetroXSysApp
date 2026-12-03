package com.petrox.petrox_app

import org.json.JSONObject

/** Resolve the supplied database name against the currently connected account. */
object GroupTargets {
    fun resolve(response: JSONObject, name: String, accountId: String): String {
        providerRequire(name.isNotBlank()) { "اسم مجموعة واتساب غير موجود في الرسالة." }
        providerRequire(response.optString("accountId") == accountId && accountId.isNotBlank()) {
            "تغير حساب واتساب أثناء البحث عن المجموعة؛ أعد المحاولة بالحساب المطلوب."
        }
        val groups = response.optJSONArray("groups")
            ?: throw ProviderOperationException("تعذر تحميل مجموعات حساب واتساب.")
        val matches = (0 until groups.length()).map { groups.getJSONObject(it) }
            .filter { it.optString("name").trim() == name.trim() }
        providerRequire(matches.isNotEmpty()) { "لم توجد المجموعة «${name.trim()}» في حساب واتساب المتصل." }
        providerRequire(matches.size == 1) { "يوجد أكثر من مجموعة باسم «${name.trim()}»؛ اجعل اسم المجموعة فريداً ثم أعد المحاولة." }
        val jid = matches.single().optString("jid")
        providerRequire(Regex("[0-9]{5,32}(-[0-9]{5,20})?@g\\.us").matches(jid)) {
            "معرف مجموعة واتساب غير صالح."
        }
        return jid
    }
}
