package com.petrox.petrox_app

import org.json.JSONObject
import java.math.BigDecimal
import java.math.BigInteger
import java.text.SimpleDateFormat
import java.util.Locale

class VoucherValidationException(message: String) : IllegalArgumentException(message)
internal fun voucherRequire(condition: Boolean, message: () -> String) {
    if (!condition) throw VoucherValidationException(message())
}

/** Values come from joined API columns; messageText is never parsed or rewritten. */
data class VoucherData(
    val id: String,
    val accountName: String,
    val debit: Boolean,
    val amount: String,
    val currency: String,
    val amountWords: String,
    val statement: String,
    val documentType: String,
    val date: String,
    val rawMessage: String,
    val messageId: String,
) {
    val title: String get() = documentType
    val displayAmount: String get() {
        val parts = amount.split('.', limit = 2)
        val whole = parts[0].replace(Regex("(?<=\\d)(?=(\\d{3})+$)"), ",")
        return whole + if (parts.size == 2) ".${parts[1]}" else ""
    }
    val notice: String get() = if (debit) "نود إشعاركم أننا قيدنا على حسابكم لدينا حسب التفاصيل التالية"
        else "نود إشعاركم أننا قيدنا لحسابكم لدينا حسب التفاصيل التالية"

    companion object {
        private fun JSONObject.value(name: String): Any? {
            val key = keys().asSequence().firstOrNull { it.equals(name, ignoreCase = true) } ?: return null
            return opt(key).takeUnless { it == JSONObject.NULL }
        }
        private fun JSONObject.text(name: String): String = value(name)?.toString().orEmpty()
        private fun JSONObject.flag(name: String): Boolean = when (val v = value(name)) {
            is Boolean -> v
            is Number -> v.toInt() != 0
            else -> v?.toString()?.lowercase() in setOf("true", "1")
        }
        private fun decimal(text: String, name: String): BigDecimal {
            voucherRequire(text.length <= 40 && Regex("[+-]?[0-9]+(?:\\.[0-9]{1,9})?").matches(text)) { "قيمة $name مفقودة أو غير صالحة في بيانات الرسالة." }
            val number = try { BigDecimal(text) } catch (_: NumberFormatException) {
                throw VoucherValidationException("قيمة $name غير صالحة في بيانات الرسالة.")
            }
            voucherRequire(number.scale() <= 9 && number.abs().toBigInteger().toString().length <= 29) {
                "قيمة $name تتجاوز دقة المبلغ المدعومة (29 خانة صحيحة و9 عشرية)."
            }
            return number
        }
        private fun plain(number: BigDecimal): String = number.stripTrailingZeros().let {
            if (it.scale() < 0) it.setScale(0) else it
        }.toPlainString()
        private fun displayDate(value: String): String {
            voucherRequire(value.isNotBlank()) { "تاريخ المستند غير موجود في الرسالة." }
            if (Regex("^\\d{4}-\\d{2}-\\d{2}(?:[T ].*)?$").matches(value)) {
                val supplied = value.take(10)
                val parser = SimpleDateFormat("yyyy-MM-dd", Locale.ROOT).apply { isLenient = false }
                try {
                    val parsed = parser.parse(supplied) ?: throw IllegalArgumentException()
                    return SimpleDateFormat("dd-MM-yyyy", Locale.ROOT).format(parsed)
                } catch (_: Exception) { throw VoucherValidationException("تاريخ المستند غير صالح في بيانات الرسالة.") }
            }
            return value
        }
        fun fromMessage(row: JSONObject): VoucherData {
            val message = row.value("message") as? JSONObject
                ?: throw VoucherValidationException("سجل الرسالة غير موجود في نتيجة API.")
            val notification = row.value("notification") as? JSONObject
                ?: throw VoucherValidationException("تهيئة إشعار الحساب غير موجودة في نتيجة API.")
            val amount = decimal(message.text("amount"), "المبلغ").abs()
            val balance = decimal(message.text("netBalance"), "الرصيد").abs()
            val currency = message.text("currencyName").trim()
            val documentNumber = message.text("documentNumber").trim()
            val documentType = message.text("documentType").trim()
            val accountName = row.text("accountName").trim()
            val raw = message.text("messageText")
            voucherRequire(raw.isNotBlank()) { "نص الرسالة فارغ." }
            voucherRequire(currency.isNotBlank()) { "عملة الرسالة غير موجودة." }
            voucherRequire(documentNumber.isNotBlank() && documentType.isNotBlank()) { "رقم المستند أو نوعه غير موجود في الرسالة." }
            voucherRequire(accountName.isNotBlank()) { "اسم الحساب غير موجود في الرسالة." }
            val signedAmount = row.text("signedAmount")
            val debit = when {
                row.value("isDebit") != null -> row.flag("isDebit")
                signedAmount.isNotBlank() -> decimal(signedAmount, "اتجاه المبلغ").signum() < 0
                else -> throw VoucherValidationException("اتجاه القيد غير موجود في بيانات API.")
            }
            val notes = message.text("notes")
            val statement = if (notification.flag("sendBalance")) {
                val signedBalance = decimal(row.text("signedBalance"), "اتجاه الرصيد")
                voucherRequire(signedBalance.abs().compareTo(balance) == 0) {
                    "الرصيد الحالي لا يطابق رصيد الرسالة المحفوظ؛ راجع بيانات الرسالة قبل إرسال صورة السند."
                }
                val direction = when { signedBalance.signum() < 0 -> "عليكم"; signedBalance.signum() > 0 -> "لكم"; else -> "" }
                listOf(notes, "الرصيد${if(direction.isEmpty()) "" else " / $direction"}: ${plain(balance)} $currency")
                    .filter { it.isNotBlank() }.joinToString("\n")
            } else notes
            return VoucherData(documentNumber, accountName, debit, plain(amount), currency,
                ArabicAmountWords.format(amount.stripTrailingZeros().let { if(it.scale()<0) it.setScale(0) else it }, currency),
                statement, documentType, displayDate(message.text("theDate")), raw, message.text("id"))
        }
        fun plainMessage(value: String, header: String, footer: String): String {
            voucherRequire(value.isNotBlank()) { "نص الرسالة فارغ." }
            return listOf(header.trim(), value, footer.trim()).filter { it.isNotEmpty() }.joinToString("\n")
        }
        fun caption(data: VoucherData, header: String, footer: String): String {
            fun bold(text: String) = text.trim().lineSequence().map { line ->
                line.trim().takeIf { it.isNotEmpty() }?.let { "*${it.trim('*')}*" }.orEmpty()
            }.joinToString("\n")
            val type = data.documentType.trim().let { if(it.startsWith('(') && it.endsWith(')')) it else "($it)" }
            val result = listOf(bold(header), bold(type), "الرقم:${data.id}", "التاريخ:${data.date}", data.rawMessage.trim(), bold(footer))
                .filter { it.isNotEmpty() }.joinToString("\n")
            voucherRequire(result.length <= 4096) { "نص تعليق صورة السند يتجاوز 4096 حرفاً." }
            return result
        }
    }
}

object VoucherLimits {
    const val MAX_HEIGHT=4200
    fun fieldErrors(voucher: VoucherData): Map<String,String> = buildMap {
        if(voucher.id.length>256) put("documentNumber","رقم المستند يتجاوز 256 حرفاً.")
        if(voucher.accountName.length>1000) put("accountName","اسم الحساب يتجاوز 1000 حرف لإنشاء الصورة.")
        if(voucher.documentType.length>256) put("documentType","اسم المستند يتجاوز 256 حرفاً لإنشاء الصورة.")
        if(voucher.date.length>100) put("theDate","تاريخ المستند يتجاوز 100 حرف.")
        if(voucher.statement.length>4096) put("notes","بيان السند يتجاوز 4096 حرفاً.")
        if(voucher.amountWords.length>2000) put("amount","تفقيط مبلغ السند يتجاوز الحد المسموح.")
    }
}

/** Integer arithmetic throughout: no Double rounding, inferred exchange rates, or guessed minor units. */
object ArabicAmountWords {
    private val ones = listOf("", "واحد", "اثنان", "ثلاثة", "أربعة", "خمسة", "ستة", "سبعة", "ثمانية", "تسعة")
    private val teens = listOf("عشرة", "أحد عشر", "اثنا عشر", "ثلاثة عشر", "أربعة عشر", "خمسة عشر", "ستة عشر", "سبعة عشر", "ثمانية عشر", "تسعة عشر")
    private val tens = listOf("", "", "عشرون", "ثلاثون", "أربعون", "خمسون", "ستون", "سبعون", "ثمانون", "تسعون")
    private val hundreds = listOf("", "مئة", "مئتان", "ثلاثمئة", "أربعمئة", "خمسمئة", "ستمئة", "سبعمئة", "ثمانمئة", "تسعمئة")
    private data class Scale(val singular: String, val dual: String, val plural: String)
    private val scales = listOf(
        Scale("", "", ""), Scale("ألف", "ألفان", "آلاف"), Scale("مليون", "مليونان", "ملايين"),
        Scale("مليار", "ملياران", "مليارات"), Scale("تريليون", "تريليونان", "تريليونات"),
        Scale("كوادريليون", "كوادريليونان", "كوادريليونات"), Scale("كوينتليون", "كوينتليونان", "كوينتليونات"),
        Scale("سيكستليون", "سيكستليونان", "سيكستليونات"), Scale("سبتيليون", "سبتيليونان", "سبتيليونات"),
        Scale("أوكتليون", "أوكتليونان", "أوكتليونات"), Scale("نونيليون", "نونيليونان", "نونيليونات"),
    )

    fun format(amount: BigDecimal, currency: String): String {
        val absolute = amount.abs()
        val whole = absolute.toBigInteger()
        voucherRequire(whole.toString().length <= 30 && amount.scale() in 0..9) { "المبلغ خارج نطاق التفقيط المدعوم." }
        val parts = mutableListOf<String>()
        parts += "${integer(whole)} $currency"
        val fraction = absolute.remainder(BigDecimal.ONE).movePointRight(absolute.scale()).toBigIntegerExact()
        if (fraction.signum() != 0) {
            // An explicit fraction preserves all decimal places without assuming whether a currency uses fils/halala/cents.
            val denominator = BigInteger.TEN.pow(absolute.scale())
            val numerator = when {
                fraction == BigInteger.ONE -> "جزء واحد"
                fraction == BigInteger.valueOf(2) -> "جزآن"
                fraction <= BigInteger.TEN -> "${integer(fraction)} أجزاء"
                else -> "${integer(fraction)} جزءاً"
            }
            parts += "$numerator من ${integer(denominator)} $currency"
        }
        return (if (amount.signum() < 0) "سالب " else "") + parts.joinToString(" و") + " فقط لا غير"
    }

    fun integer(value: BigInteger): String {
        voucherRequire(value.signum() >= 0 && value.toString().length <= 30) { "العدد خارج نطاق التفقيط المدعوم." }
        if (value == BigInteger.ZERO) return "صفر"
        var remaining = value
        val groups = mutableListOf<String>()
        var scale = 0
        while (remaining.signum() != 0) {
            val group = remaining.mod(BigInteger.valueOf(1000)).toInt()
            if (group != 0) groups.add(0, if (scale == 0) belowThousand(group) else scaled(group, scales[scale]))
            remaining = remaining.divide(BigInteger.valueOf(1000))
            scale++
        }
        return groups.joinToString(" و")
    }

    private fun scaled(value: Int, scale: Scale): String = when {
        value == 1 -> scale.singular
        value == 2 -> scale.dual
        value in 3..10 -> "${belowThousand(value)} ${scale.plural}"
        value % 100 == 0 -> "${if (value == 200) "مئتا" else hundreds[value / 100]} ${scale.singular}"
        value > 100 && value % 100 in 1..10 -> scaled(value / 100 * 100, scale) + " و" + scaled(value % 100, scale)
        else -> "${belowThousand(value)} ${scale.singular}اً"
    }

    private fun belowThousand(value: Int): String {
        val rest = value % 100
        val lower = when {
            rest < 10 -> ones[rest]
            rest < 20 -> teens[rest - 10]
            rest % 10 == 0 -> tens[rest / 10]
            else -> "${ones[rest % 10]} و${tens[rest / 10]}"
        }
        return listOf(hundreds[value / 100], lower).filter(String::isNotEmpty).joinToString(" و")
    }
}
