package com.petrox.petrox_app

import android.Manifest
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.telephony.SmsManager
import android.telephony.SubscriptionManager

/** Native SMS submission usable after the Flutter activity has been destroyed. */
object ProviderSmsSender {
    data class Prepared(val manager: SmsManager, val parts: ArrayList<String>)
    @Suppress("DEPRECATION")
    fun prepare(context: Context,text: String): Prepared {
        providerRequire(context.checkSelfPermission(Manifest.permission.SEND_SMS)==PackageManager.PERMISSION_GRANTED) { "صلاحية SMS غير متاحة." }
        providerRequire(text.isNotBlank() && text.length <= 5000) { "يجب أن يكون نص SMS من 1 إلى 5000 حرف." }
        providerRequire(context.packageManager.hasSystemFeature(PackageManager.FEATURE_TELEPHONY) || context.packageManager.hasSystemFeature("android.hardware.telephony.messaging")) { "الجهاز لا يدعم إرسال SMS." }
        var id=SubscriptionManager.getDefaultSmsSubscriptionId()
        if (!SubscriptionManager.isValidSubscriptionId(id) && context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE)==PackageManager.PERMISSION_GRANTED) {
            val active=context.getSystemService(SubscriptionManager::class.java)?.activeSubscriptionInfoList ?: emptyList()
            if (active.size==1) id=active[0].subscriptionId
        }
        providerRequire(SubscriptionManager.isValidSubscriptionId(id)) { "عيّن شريحة SMS الافتراضية في إعدادات Android لإتمام الإرسال التلقائي." }
        val manager=if(Build.VERSION.SDK_INT>=31) context.getSystemService(SmsManager::class.java).createForSubscriptionId(id) else SmsManager.getSmsManagerForSubscriptionId(id)
        val parts=manager.divideMessage(text)
        providerRequire(parts.size in 1..100) { "عدد أجزاء الرسالة يتجاوز الحد المسموح." }
        return Prepared(manager,parts)
    }
    fun send(context: Context,id: String,phone: String,prepared: Prepared) {
        SmsStore.create(context,SmsState.pending(id,prepared.parts.size,System.currentTimeMillis()))
        val sent=ArrayList<PendingIntent>(); val delivered=ArrayList<PendingIntent>()
        prepared.parts.indices.forEach { part ->
            sent.add(receipt(context,id,part,SmsResultReceiver.ACTION_SENT))
            delivered.add(receipt(context,id,part,SmsResultReceiver.ACTION_DELIVERED))
        }
        if(prepared.parts.size==1) prepared.manager.sendTextMessage("+$phone",null,prepared.parts[0],sent[0],delivered[0])
        else prepared.manager.sendMultipartTextMessage("+$phone",null,prepared.parts,sent,delivered)
    }
    private fun receipt(context: Context,id: String,part: Int,action: String): PendingIntent {
        val kind=if(action==SmsResultReceiver.ACTION_SENT) "sent" else "delivered"
        val intent=Intent(context,SmsResultReceiver::class.java).setAction(action)
            .setData(Uri.parse("messageapp-sms://$kind/$id/$part"))
            .putExtra(SmsResultReceiver.EXTRA_ID,id).putExtra(SmsResultReceiver.EXTRA_PART,part)
        val mutable=if(action==SmsResultReceiver.ACTION_DELIVERED) { if(Build.VERSION.SDK_INT>=31) PendingIntent.FLAG_MUTABLE else 0 } else PendingIntent.FLAG_IMMUTABLE
        return PendingIntent.getBroadcast(context,part,intent,PendingIntent.FLAG_UPDATE_CURRENT or mutable)
    }
}

