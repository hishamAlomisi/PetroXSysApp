package com.petrox.petrox_app

/** E.164 destinations without '+', as required by the local WhatsApp gateway. */
object PhoneTargets {
    fun ascii(value: String): String = buildString {
        value.forEach { ch -> append(when(ch) {
            in '\u0660'..'\u0669' -> '0' + (ch - '\u0660')
            in '\u06f0'..'\u06f9' -> '0' + (ch - '\u06f0')
            else -> ch
        }) }
    }
    fun digitsKey(value: String): String = ascii(value).filter { it in '0'..'9' }
    fun normalize(value: String): String {
        val supplied = ascii(value).trim()
        require(supplied.isNotBlank() && supplied.all { it in '0'..'9' || it in "+ -().\t" }) { "رقم الهاتف يحتوي على حروف أو رموز غير صالحة." }
        val compact = supplied.filter { it !in " -().\t" }
        require(compact.count { it == '+' } <= 1 && (!compact.contains('+') || compact.startsWith('+'))) { "علامة مفتاح الدولة في رقم الهاتف غير صالحة." }
        val explicit = compact.startsWith('+') || compact.startsWith("00")
        var number = when { compact.startsWith('+') -> compact.drop(1); compact.startsWith("00") -> compact.drop(2); else -> compact }
        require(number.isNotEmpty() && number.all { it in '0'..'9' }) { "رقم الهاتف فارغ أو غير صالح." }
        if (!explicit && !number.startsWith("967")) {
            val local = if(number.startsWith('0')) number.drop(1) else number
            if(local.length in 6..9) number = "967$local"
        }
        require(number.length in 8..15 && number.first() != '0') { "رقم الهاتف غير صالح؛ تحقق من الرقم ومفتاح الدولة." }
        if (number.startsWith("967")) require(number.drop(3).length in 6..9 && number[3] != '0') { "رقم الهاتف اليمني غير صالح." }
        return number
    }
}
