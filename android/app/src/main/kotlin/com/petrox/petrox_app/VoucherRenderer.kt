package com.petrox.petrox_app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.text.Layout
import android.text.StaticLayout
import android.text.TextDirectionHeuristics
import android.text.TextPaint
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.MultiFormatWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.round

/** Android Canvas keeps voucher generation available while Flutter is not running. */
data class VoucherRenderResult(val filePath: String, val caption: String)

class VoucherRenderer(private val context: Context) {
    fun render(voucher: VoucherData, headerText: String, footerText: String): VoucherRenderResult {
        val caption = VoucherData.caption(voucher, headerText, footerText)
        val bytes = renderBytes(voucher)
        val directory = java.io.File(context.cacheDir, "petrox-vouchers").apply { mkdirs() }
        val file = java.io.File.createTempFile("voucher-", ".png", directory)
        try { file.writeBytes(bytes) } catch (error: Exception) { file.delete(); throw error }
        return VoucherRenderResult(file.absolutePath, caption)
    }
    companion object {
        private val WIDTH = 952f
        private val SCALE = 2f
        private val BLUE = 0xff193986.toInt()
        private val LABEL = 0xff465a7c.toInt()
        private val INK = 0xff151515.toInt()
        private val BORDER = 0xff202020.toInt()
    }

    /** This is a content checksum, not a signature or an online verification URL. */
    fun qrPayload(voucher: VoucherData): String {
        val canonical = JSONArray().put(voucher.id).put(voucher.accountName).put(voucher.debit)
            .put(voucher.amount).put(voucher.currency).put(voucher.amountWords).put(voucher.statement)
            .put(voucher.documentType).put(voucher.date).toString()
        val digest = MessageDigest.getInstance("SHA-256").digest(canonical.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it.toInt() and 255) }
        return JSONObject().put("schema", "petrox-voucher/1")
            .put("id", voucher.id).put("type", if (voucher.debit) "debit" else "credit")
            .put("account", voucher.accountName).put("amount", voucher.amount)
            .put("currency", voucher.currency).put("documentType", voucher.documentType)
            .put("date", voucher.date).put("contentSha256", digest).toString()
    }

    fun renderBytes(voucher: VoucherData): ByteArray {
        val fieldErrors=VoucherLimits.fieldErrors(voucher)
        if(fieldErrors.isNotEmpty()) throw VoucherValidationException(fieldErrors.values.joinToString("\n"))
        val bitmaps=mutableListOf<Bitmap>()
        try { return renderChecked(context,voucher,bitmaps) }
        catch (_: OutOfMemoryError) { throw VoucherValidationException(mapOf("MessageText" to "الذاكرة المتاحة لا تكفي لإنشاء صورة السند؛ أغلق التطبيقات الأخرى أو اختصر البيان ثم أعد المحاولة.").values.joinToString("\n")) }
        finally { bitmaps.asReversed().forEach { if(!it.isRecycled) it.recycle() } }
    }

    private fun renderChecked(context: Context,voucher: VoucherData,bitmaps: MutableList<Bitmap>): ByteArray {
        val bold = Typeface.createFromAsset(context.assets, "voucher/Cairo-Bold.ttf")
        val cells = mutableListOf<Cell>()
        fun cell(text: String, left: Float, top: Float, width: Float, height: Float,
                 size: Float = 17f, color: Int = INK, face: Typeface = bold,
                 alignment: Layout.Alignment = Layout.Alignment.ALIGN_CENTER,
                 border: Boolean = true, fill: Int? = null, bottomAligned: Boolean = false): Cell {
            val cell = Cell(RectF(left, top, left + width, top + height),
                layout(text, width - 18f, size, color, face, alignment), border, fill, bottomAligned)
            cells.add(cell)
            return cell
        }
        fun textHeight(text: String, width: Float, size: Float = 17f, face: Typeface = bold): Float =
            layout(text, width - 18f, size, INK, face, Layout.Alignment.ALIGN_CENTER).height.toFloat() + 4f

        val qr = try {
            MultiFormatWriter().encode(qrPayload(voucher), BarcodeFormat.QR_CODE, 0, 0,
                mapOf(EncodeHintType.CHARACTER_SET to "UTF-8", EncodeHintType.MARGIN to 4,
                    EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M))
        } catch (_: Exception) {
            throw VoucherValidationException(mapOf("AccountName" to "بيانات تعريف السند مجتمعة أطول من سعة رمز QR؛ اختصر اسم الحساب أو اسم المستند.").values.joinToString("\n"))
        }
        // An integer number of physical pixels per module keeps every QR edge sharp.
        val modulePixels = max(2, 240 / qr.width)
        val qrBitmap = Bitmap.createBitmap(qr.width * modulePixels, qr.height * modulePixels, Bitmap.Config.ARGB_8888).also(bitmaps::add)
        for (y in 0 until qr.height) for (x in 0 until qr.width) {
            val color = if (qr[x, y]) Color.BLACK else Color.WHITE
            for (dy in 0 until modulePixels) for (dx in 0 until modulePixels) {
                qrBitmap.setPixel(x * modulePixels + dx, y * modulePixels + dy, color)
            }
        }

        val left = 22f
        val right = 944f
        val fullWidth = right - left
        var row = 163f
        // Keep hyphenated numeric dates and identifiers in their supplied order
        // inside the surrounding RTL label. These isolates are display-only.
        val dateText = "التاريخ: \u2066${voucher.date}\u2069"
        val numberText = "رقم المستند: \u2066${voucher.id}\u2069"
        val topHeight = max(48f, max(textHeight(voucher.title, 468f, 20f),
            max(textHeight(numberText, 214f, 18f), textHeight(dateText, 214f, 18f))))
        cell(dateText, left, row, 214f, topHeight, 18f)
        cell(voucher.title, 250f, row, 468f, topHeight, 20f, Color.WHITE, border = false, fill = BLUE)
        cell(numberText, 730f, row, 214f, topHeight, 18f)
        row += topHeight + 6f

        val nameHeight = max(40f, max(textHeight(voucher.accountName, 780f, 23f),
            textHeight("اسم الحساب", 136f, 19f)))
        cell("اسم الحساب", 808f, row, 136f, nameHeight, 19f, LABEL)
        cell(voucher.accountName, left, row, 780f, nameHeight, 23f)
        row += nameHeight + 8f

        val noticeHeight = max(40f, textHeight(voucher.notice, fullWidth, 19f))
        cell(voucher.notice, left, row, fullWidth, noticeHeight, 19f)
        row += noticeHeight + 6f

        val halfWidth = (fullWidth - 8f) / 2f
        val amountLeft = left + halfWidth + 8f
        val labelHeight = max(39f, textHeight("مبلغ الحساب", halfWidth, 19f))
        cell("مبلغ الحساب", amountLeft, row, halfWidth, labelHeight, 19f, LABEL)
        cell("عملة الحساب", left, row, halfWidth, labelHeight, 19f, LABEL)
        row += labelHeight + 6f
        val valueHeight = max(40f, max(textHeight(voucher.displayAmount, halfWidth, 20f), textHeight(voucher.currency, halfWidth, 20f)))
        cell(voucher.displayAmount, amountLeft, row, halfWidth, valueHeight, 20f)
        cell(voucher.currency, left, row, halfWidth, valueHeight, 20f)
        row += valueHeight + 6f

        val wordsHeight = max(40f, textHeight(voucher.amountWords, fullWidth, 20f))
        cell(voucher.amountWords, left, row, fullWidth, wordsHeight, 20f)
        row += wordsHeight + 14f

        val qrSize = qrBitmap.width / SCALE
        val qrPanelWidth = max(136f, qrSize + 10f)
        val statementLeft = left + qrPanelWidth + 8f
        val statementWidth = right - statementLeft
        val statementLabelHeight = max(40f, textHeight("البيان", statementWidth, 20f))
        val statementTop = row + statementLabelHeight + 7f
        val statementHeight = max(qrSize + 10f - statementLabelHeight - 7f,
            max(109f, textHeight(voucher.statement, statementWidth, 17f) + 8f))
        cell("البيان", statementLeft, row, statementWidth, statementLabelHeight, 20f, LABEL)
        cell(voucher.statement, statementLeft, statementTop, statementWidth, statementHeight,
            17f, bottomAligned = true)
        val bottom = statementTop + statementHeight
        val qrPanel = RectF(left, row, left + qrPanelWidth, bottom)
        val footerTop = bottom + 18f
        val footerText = "هذا إشعار آلي ولا يحتاج ختم أو توقيع"
        val footerLayout = layout(footerText, 302f, 13f, Color.WHITE, bold, Layout.Alignment.ALIGN_CENTER)
        val footerHeight = max(38f, footerLayout.height + 4f)
        val height = ceil(footerTop + footerHeight + 6f).toInt()
        if(height>VoucherLimits.MAX_HEIGHT) throw VoucherValidationException(mapOf("MessageText" to "نص السند طويل جداً لإنشاء صورة واضحة؛ اختصر البيان أو الأسطر.").values.joinToString("\n"))

        // Leave room for PNG, Base64 and the gateway body rather than allocating
        // a maximum-height bitmap when the application's heap is already full.
        val heap=Runtime.getRuntime()
        val available=heap.maxMemory()-heap.totalMemory()+heap.freeMemory()
        val bitmapBytes=(WIDTH*SCALE).toLong()*(height*SCALE).toLong()*4L
        if(bitmapBytes>available/2) throw VoucherValidationException(mapOf("MessageText" to "الذاكرة المتاحة لا تكفي لإنشاء صورة السند؛ اختصر البيان أو أغلق التطبيقات الأخرى ثم أعد المحاولة.").values.joinToString("\n"))

        val output = Bitmap.createBitmap((WIDTH * SCALE).toInt(), (height * SCALE).toInt(), Bitmap.Config.ARGB_8888).also(bitmaps::add)
        try {
            val canvas = Canvas(output)
            canvas.drawColor(Color.WHITE)
            canvas.scale(SCALE, SCALE)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG)
            paint.style = Paint.Style.FILL
            paint.color = 0xfff5f8fc.toInt()
            canvas.drawRoundRect(RectF(8f, 8f, WIDTH - 8f, 138f), 10f, 10f, paint)
            val logo = context.assets.open("voucher/petrox-logo.png").use { BitmapFactory.decodeStream(it) }
                ?: throw VoucherValidationException("تعذّر تحميل شعار PetroX.")
            try {
                val area = RectF(20f, 20f, 374f, 122f)
                val factor = minOf(area.width()/logo.width, area.height()/logo.height)
                val logoWidth = logo.width*factor
                val logoHeight = logo.height*factor
                val logoBounds = RectF(area.centerX()-logoWidth/2, area.centerY()-logoHeight/2,
                    area.centerX()+logoWidth/2, area.centerY()+logoHeight/2)
                paint.isFilterBitmap = true
                canvas.drawBitmap(logo, null, logoBounds, paint)
            } finally { logo.recycle() }
            fun headerLine(value: String, top: Float, size: Float, color: Int) {
                val text = layout(value, 520f, size, color, bold, Layout.Alignment.ALIGN_CENTER)
                canvas.save()
                canvas.translate(402f, top)
                text.draw(canvas)
                canvas.restore()
            }
            headerLine("بترو إكس", 14f, 25f, BLUE)
            headerLine("PetroX", 51f, 25f, BLUE)
            headerLine("إدارة المحطات والحسابات", 98f, 15f, LABEL)
            paint.color = BLUE
            canvas.drawRect(RectF(20f, 144f, 934f, 147f), paint)
            for (item in cells) item.draw(canvas, paint)
            paint.style = Paint.Style.STROKE
            paint.color = BORDER
            paint.strokeWidth = 2f
            canvas.drawRoundRect(qrPanel, 8f, 8f, paint)
            // No filtering: module boundaries are exact at the final 2x resolution.
            paint.isFilterBitmap = false
            val qrLeft = round((qrPanel.left + (qrPanel.width() - qrSize) / 2f) * SCALE) / SCALE
            val qrTop = round((qrPanel.top + (qrPanel.height() - qrSize) / 2f) * SCALE) / SCALE
            canvas.drawBitmap(qrBitmap, null, RectF(qrLeft, qrTop, qrLeft + qrSize, qrTop + qrSize), paint)
            paint.style = Paint.Style.FILL
            paint.color = BLUE
            canvas.drawRoundRect(RectF(316f, footerTop, 636f, footerTop + footerHeight), 25f, 25f, paint)
            canvas.save()
            canvas.translate(325f, footerTop + (footerHeight - footerLayout.height) / 2f)
            footerLayout.draw(canvas)
            canvas.restore()
            val bytes = ByteArrayOutputStream().use { stream ->
                voucherRequire(output.compress(Bitmap.CompressFormat.PNG, 100, stream)) { "تعذّر تجهيز صورة السند." }
                stream.toByteArray()
            }
            voucherRequire(bytes.size <= 5 * 1024 * 1024) { "حجم صورة السند يتجاوز 5 ميغابايت." }
            return bytes
        } finally {
            output.recycle()
            qrBitmap.recycle()
        }
    }

    private fun layout(value: String, width: Float, size: Float, color: Int, font: Typeface,
                       alignment: Layout.Alignment): StaticLayout {
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textSize = size; this.color = color; typeface = font }
        return StaticLayout.Builder.obtain(value, 0, value.length, paint, width.toInt().coerceAtLeast(1))
            .setAlignment(alignment)
            .setTextDirection(if (value.any(Char::isLetter)) TextDirectionHeuristics.FIRSTSTRONG_RTL
                else TextDirectionHeuristics.LTR)
            .setIncludePad(false).setLineSpacing(1f, 1f).build()
    }

    private data class Cell(val bounds: RectF, val text: StaticLayout, val border: Boolean,
                            val fill: Int?, val bottomAligned: Boolean) {
        fun draw(canvas: Canvas, paint: Paint) {
            check(text.height <= bounds.height()) { "Voucher cell text overflow" }
            fill?.let {
                paint.style = Paint.Style.FILL
                paint.color = it
                canvas.drawRoundRect(bounds, 8f, 8f, paint)
            }
            if (border) {
                paint.style = Paint.Style.STROKE
                paint.color = BORDER
                paint.strokeWidth = 2f
                canvas.drawRoundRect(bounds, 8f, 8f, paint)
            }
            canvas.save()
            val textTop = if (bottomAligned) max(bounds.top + 4f, bounds.bottom - text.height - 7f)
                else bounds.top + (bounds.height() - text.height) / 2f
            canvas.translate(bounds.left + 9f, textTop)
            text.draw(canvas)
            canvas.restore()
        }
    }
}
