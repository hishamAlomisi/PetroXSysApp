package com.petrox.petrox_app

import android.app.Activity
import android.app.Instrumentation
import android.graphics.BitmapFactory
import android.os.Bundle
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.HybridBinarizer
import org.json.JSONObject
import java.io.File
import java.math.BigDecimal

/** Synthetic local fixtures only: no network, SMS, worker or WhatsApp runtime. */
class VoucherVerificationInstrumentation : Instrumentation() {
    override fun onCreate(arguments: Bundle?) { super.onCreate(arguments); start() }
    override fun onStart() {
        val evidence=Bundle()
        var checks=0
        fun verify(value: Boolean, detail: String) { check(value) { detail }; checks++ }
        fun rejects(block: () -> Unit) {
            var failed=false
            try { block() } catch (_: VoucherValidationException) { failed=true }
            verify(failed,"Invalid voucher must be rejected")
        }
        fun fixture(debit: Boolean=true, balance: Boolean=true)=JSONObject().put("message",JSONObject()
            .put("id","7001").put("documentNumber","12345").put("documentType","سند قيد بسيط")
            .put("theDate","2026-11-18T13:14:15").put("notes","بيان مباشر من عمود الملاحظات؛ أرقام أخرى 999 لا تغيّر المبلغ")
            .put("messageText","من لدى حسابنا\nالرصيد: 999 دولار\nنص الرسالة كامل 888")
            .put("amount","15000.123456789").put("currencyName","ريال يمني").put("netBalance","25000.123456789"))
            .put("notification",JSONObject().put("sendBalance",balance)).put("accountName","حساب تجريبي PetroX")
            .put("isDebit",debit).put("signedAmount",if(debit) "-15000.123456789" else "15000.123456789")
            .put("signedBalance",if(debit) "-25000.123456789" else "25000.123456789")
        try {
            val row=fixture()
            val debit=VoucherData.fromMessage(row)
            verify(debit.amount=="15000.123456789","Amount must be read from exact API decimal")
            verify(debit.displayAmount=="15,000.123456789","Display thousands/fractions")
            verify(debit.date=="18-11-2026","SQL timestamp uses supplied date")
            verify(debit.debit,"Debit metadata")
            verify(debit.statement.startsWith("بيان مباشر"),"Notes remain structured")
            verify(debit.statement.contains("الرصيد / عليكم: 25000.123456789 ريال يمني"),"Structured balance direction")
            verify(!debit.statement.contains("888"),"No parsing/reuse of message body for statement")
            verify(debit.rawMessage==row.getJSONObject("message").getString("messageText"),"Raw body preserved")
            val plain=VoucherData.plainMessage(debit.rawMessage,"بداية","نهاية")
            verify(plain=="بداية\n${debit.rawMessage}\nنهاية","Plain SMS and WhatsApp preserve full body")
            val caption=VoucherData.caption(debit,"*بداية*\nسطر آخر","نهاية")
            verify(caption=="*بداية*\n*سطر آخر*\n*(سند قيد بسيط)*\nالرقم:12345\nالتاريخ:18-11-2026\n${debit.rawMessage.trim()}\n*نهاية*","Reference WhatsApp caption")
            val credit=VoucherData.fromMessage(fixture(false))
            verify(!credit.debit && credit.statement.contains(" / لكم:"),"Credit direction")
            val noBalance=VoucherData.fromMessage(fixture(balance=false))
            verify(!noBalance.statement.contains("الرصيد"),"Account option controls balance")
            val caseRow=fixture().apply {
                getJSONObject("message").put("Amount",getJSONObject("message").remove("amount"))
            }
            verify(VoucherData.fromMessage(caseRow).amount==debit.amount,"Actual SQL field casing supported")
            val huge=fixture().apply { getJSONObject("message").put("amount","12345678901234567890123456789.123456789") }
            verify(VoucherData.fromMessage(huge).amount=="12345678901234567890123456789.123456789","Decimal38,9 precision retained")
            verify(ArabicAmountWords.format(BigDecimal("0.000000001"),"ريال").contains("جزء واحد من مليار"),"Fraction precision without guessed minor units")
            rejects { VoucherData.fromMessage(fixture().apply { remove("isDebit"); remove("signedAmount") }) }
            rejects { VoucherData.fromMessage(fixture().apply { getJSONObject("message").put("amount","1e1000000") }) }
            rejects { VoucherData.fromMessage(fixture().apply { getJSONObject("message").put("amount","1.1234567890") }) }
            rejects { VoucherData.fromMessage(fixture().apply { getJSONObject("message").put("theDate","2026-99-18") }) }
            rejects { VoucherData.fromMessage(fixture().apply { getJSONObject("message").put("messageText","") }) }
            rejects { VoucherData.fromMessage(fixture().apply { getJSONObject("message").put("netBalance","25001") }) }
            rejects { VoucherData.caption(debit.copy(rawMessage="س".repeat(4096)),"بداية","") }
            val directory=File(targetContext.getExternalFilesDir(null),"voucher-previews").apply { mkdirs() }
            val renderer=VoucherRenderer(targetContext)
            val standard=debit.copy(amount="15000",amountWords=ArabicAmountWords.format(BigDecimal("15000"),"ريال يمني"))
            val long=standard.copy(accountName="مؤسسة اختبار طويلة للاسم المتعدد الأسطر ".repeat(9),
                statement="الرصيد / عليكم: 25000 ريال يمني\n"+"بيان حساب عربي طويل يجب أن يظهر كاملاً دون اقتطاع. ".repeat(55))
            for((name,voucher) in listOf("sample" to standard,"fraction" to debit,"credit" to credit,"long" to long)) {
                val result=renderer.render(voucher,"بتروكس","شكراً لتعاملكم معنا")
                val bytes=File(result.filePath).readBytes()
                verify(bytes.size<=5*1024*1024,"PNG limit")
                val bitmap=BitmapFactory.decodeByteArray(bytes,0,bytes.size)
                try {
                    verify(bitmap.width==1904 && bitmap.height<=8400,"Dynamic PNG bounds")
                    val pixels=IntArray(bitmap.width*bitmap.height)
                    bitmap.getPixels(pixels,0,bitmap.width,0,0,bitmap.width,bitmap.height)
                    val decoded=MultiFormatReader().decode(BinaryBitmap(HybridBinarizer(RGBLuminanceSource(bitmap.width,bitmap.height,pixels))),
                        mapOf(DecodeHintType.CHARACTER_SET to "UTF-8",DecodeHintType.TRY_HARDER to true)).text
                    verify(decoded==renderer.qrPayload(voucher),"PNG QR decodes to exact structured contents")
                    val data=JSONObject(decoded)
                    verify(data.getString("schema")=="petrox-voucher/1" && data.getString("amount")==voucher.amount,"QR identifies PetroX and exact amount")
                    File(directory,"$name.png").writeBytes(bytes)
                    evidence.putString("${name}_dimensions","${bitmap.width}x${bitmap.height}")
                } finally { bitmap.recycle(); File(result.filePath).delete() }
            }
            verify(renderer.qrPayload(standard)!=renderer.qrPayload(standard.copy(statement=standard.statement+"تعديل")),"QR checksum covers complete statement")
            evidence.putInt("assertions",checks)
            evidence.putBoolean("no_live_messages_submitted",true)
            evidence.putString("preview_directory",directory.absolutePath)
            finish(Activity.RESULT_OK,evidence)
        } catch (error: Throwable) {
            evidence.putString("failure","${error.javaClass.simpleName}: ${error.message}")
            evidence.putInt("assertions",checks)
            finish(Activity.RESULT_CANCELED,evidence)
        }
    }
}
