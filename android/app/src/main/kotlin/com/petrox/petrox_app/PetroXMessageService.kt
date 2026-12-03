package com.petrox.petrox_app

import android.app.*
import android.content.*
import android.content.pm.ServiceInfo
import android.os.*
import android.util.Base64
import com.google.gson.JsonObject
import com.microsoft.signalr.HubConnection
import com.microsoft.signalr.HubConnectionBuilder
import com.microsoft.signalr.HubConnectionState
import com.microsoft.signalr.HttpRequestException
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/** SignalR pushes are persisted first; a single native worker sends and verifies each channel. */
class PetroXMessageService : Service() {
    private val worker=ScheduledThreadPoolExecutor(1)
    private val stopping=AtomicBoolean(false)
    private var hub: HubConnection?=null
    private var wakeLock: PowerManager.WakeLock?=null
    private lateinit var store: PetroXMessageStore
    private lateinit var settings: JSONObject
    private var token=""
    private var source=""
    private var connectionAttempt=0
    private var checkingScheduled=false
    private val drainQueued=AtomicBoolean(false)
    private var lastMessageAt=0L
    private var leaseId=""
    private var leaseToken=""
    private var leaseVersion=""
    private var leaseRenewedAt=0L
    private var deliveryAliases: List<String> = emptyList()
    override fun onCreate() {
        super.onCreate(); active=this;store=PetroXMessageStore.get(this)
        worker.removeOnCancelPolicy=true;worker.setExecuteExistingDelayedTasksAfterShutdownPolicy(false)
        showNotification()
        wakeLock=getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK,"PetroX:Messages").apply { setReferenceCounted(false);acquire() }
    }
    override fun onStartCommand(intent: Intent?,flags: Int,startId: Int): Int {
        if(intent?.action==ACTION_STOP) { stopWork();return START_NOT_STICKY }
        if(stopping.get()) return START_NOT_STICKY
        if(intent?.action==ACTION_START && hub==null) worker.execute {
            try {
                settings=PetroXMessageSettings.load(this);token=PetroXMessageSettings.token(this)
                providerRequire(token.isNotBlank() && settings.optString("apiUrl").isNotBlank()) { "سجّل جهاز الإرسال أولاً." }
                source=MessageDigest.getInstance("SHA-256").digest(settings.getString("apiUrl").toByteArray()).joinToString(""){"%02x".format(it.toInt() and 255)}
                connect()
            } catch(error: Exception) { phase="error";message=ProviderErrors.message(error,"تعذر بدء الاتصال بخدمة الرسائل.");stopSelf() }
        }
        if(intent?.action==ACTION_RETRY) worker.execute { store.retryFailures();drain() }
        return START_NOT_STICKY
    }
    override fun onBind(intent: Intent?): IBinder?=null
    private fun connect() {
        if(stopping.get()) return
        if(hub?.connectionState==HubConnectionState.CONNECTED) return
        val previous=hub;hub=null;runCatching { previous?.stop()?.subscribe() }
        phase="connecting";message="جارٍ الاتصال المستمر بخادم الرسائل…"
        val next=HubConnectionBuilder.create(settings.getString("apiUrl")+"/hubs/messages").withHeader("X-PetroX-Device-Token",token).build()
        hub=next
        next.on("PendingMessages",{ payload: JsonObject ->
            try {
                val items=JSONObject(payload.toString()).optJSONArray("items") ?: JSONArray()
                for(i in 0 until items.length()) store.enqueue(source,items.getJSONObject(i))
                queueDrain()
            } catch(_: Exception) { phase="error";message="تعذر حفظ الدفعة الواردة؛ ستصل من الخادم بعد استعادة الاتصال.";next.stop().subscribe() }
        },JsonObject::class.java)
        next.on("DeviceRevoked",{ _: JsonObject ->
            phase="revoked";message="ألغي تسجيل جهاز الإرسال. أعد تسجيله من الإعدادات."
            stopWork(false)
        },JsonObject::class.java)
        next.onClosed { _ ->
            if(!stopping.get() && hub===next) {
                phase="reconnecting";message="انقطع اتصال الخادم؛ جارٍ إعادة الاتصال لاستلام الرسائل."
                val seconds=(3L shl connectionAttempt.coerceAtMost(3)).coerceAtMost(30)
                connectionAttempt++
                try { worker.schedule({ if(!stopping.get()) connect() },seconds,TimeUnit.SECONDS) } catch(_: Exception) { }
            }
        }
        try { providerRequire(next.start().blockingAwait(30,TimeUnit.SECONDS)) { "انتهت مهلة الاتصال بخادم الرسائل." };ensureActive();connectionAttempt=0;running=true;phase="connected";message="الاتصال نشط؛ بانتظار الرسائل الواردة من الخادم.";next.send("Ready");queueDrain() }
        catch(error: Exception) {
            var cause: Throwable?=error
            var rejected=false
            repeat(8) { if(cause is HttpRequestException && (cause as HttpRequestException).statusCode in listOf(401,403)) rejected=true;cause=cause?.cause }
            if(rejected) { phase="revoked";message="تسجيل جهاز الإرسال لم يعد صالحاً؛ أعد تسجيل الجهاز.";stopWork(false) }
            else if(!stopping.get()) { phase="reconnecting";message="تعذر اتصال الخادم؛ ستُستأنف الجلسة تلقائياً.";worker.schedule({ connect() },10,TimeUnit.SECONDS) }
        }
    }
    private fun ensureActive() { providerRequire(!stopping.get() && !Thread.currentThread().isInterrupted) { "توقف الإرسال." } }
    private fun queueDrain() {
        if(stopping.get() || !drainQueued.compareAndSet(false,true)) return
        try { worker.execute { drainQueued.set(false);if(!stopping.get()) drain() } } catch(_: Exception) { drainQueued.set(false) }
    }
    private fun api(path: String,body: JSONObject): PetroXMessageHttp.Response {
        ensureActive()
        val result=PetroXMessageHttp.request(settings.getString("apiUrl")+"/api/v1/messages/"+path,"POST",body,deviceToken=token)
        if(result.status==401 || result.status==403) { phase="revoked";message="تسجيل جهاز الإرسال لم يعد صالحاً؛ أعد تسجيل الجهاز.";stopWork(false) }
        return result
    }
    private fun leaseBody()=JSONObject().put("version",leaseVersion).put("leaseToken",leaseToken)
    private fun renew(force: Boolean=false) {
        ensureActive()
        if(leaseToken.isNotBlank() && (force || SystemClock.elapsedRealtime()-leaseRenewedAt>=60000)) {
            providerRequire(api("$leaseId/renew",leaseBody()).status in 200..299) { "تعذر تجديد حجز الرسالة؛ تُحقق النتائج السابقة قبل استئنافها." }
            leaseRenewedAt=SystemClock.elapsedRealtime()
        }
    }
    private fun drain() {
        if(stopping.get() || source.isBlank()) return
        if(!cycleOwner.compareAndSet(null,this)) return
        try {
        settings=PetroXMessageSettings.load(this)
        var awaiting=false
        for(row in store.incoming(source)) {
            ensureActive()
            val id=row.getJSONObject("message").get("id").toString()
            if(store.failure(source,id) && !settings.optBoolean("retryFailed")) { if(settings.optBoolean("stopOnFailed")) break else continue }
            val spacing=settings.optInt("intervalSeconds",5)*1000L-(SystemClock.elapsedRealtime()-lastMessageAt)
            if(spacing>0) pause(spacing,false)
            try { if(!process(row)) awaiting=true }
            catch(error: Exception) {
                if(stopping.get()) break
                val text=ProviderErrors.message(error,"تعذرت معالجة الرسالة؛ حُفظت النتيجة للتحقق قبل إعادة الإرسال.")
                store.failed(source,id,row,text);phase="error";message=text
                if(settings.optBoolean("stopOnFailed")) break
            } finally {
                if(leaseToken.isNotBlank() && !stopping.get()) runCatching { api("$leaseId/release",leaseBody()) }
                leaseToken="";leaseId="";lastMessageAt=SystemClock.elapsedRealtime()
            }
        }
        if(!stopping.get() && phase!="error") { phase="connected";message=if(awaiting) "طلبات قُبلت؛ جارٍ التحقق من نتائج الإرسال." else "الاتصال نشط؛ بانتظار الرسائل الواردة من الخادم." }
        // This timer verifies already submitted operations only. It never requests new messages.
        if(awaiting && !checkingScheduled && !stopping.get()) {
            checkingScheduled=true;worker.schedule({ checkingScheduled=false;if(!stopping.get()) drain() },5,TimeUnit.SECONDS)
        }
        } finally { cycleOwner.compareAndSet(this,null) }
    }
    private fun process(incoming: JSONObject): Boolean {
        val id=incoming.getJSONObject("message").get("id").toString();val version=incoming.getString("version")
        phase="claiming";message="جارٍ حجز الرسالة $id للإرسال…"
        val claimed=api("$id/claim",JSONObject().put("version",version))
        if(claimed.status !in 200..299) {
            // A pushed snapshot may become stale, or another enrolled device may own the lease.
            if(claimed.status==409 || claimed.status==404) { store.removeIncoming(source,id);return true }
            throw ProviderOperationException("تعذر حجز الرسالة لدى الخادم.")
        }
        val data=claimed.data();val row=data.getJSONObject("row")
        leaseId=id;leaseVersion=row.getString("version");leaseToken=data.getString("leaseToken");leaseRenewedAt=SystemClock.elapsedRealtime()
        val required=row.getJSONArray("requiredDeliveryKeys");val confirmed=row.optJSONArray("deliveredKeys") ?: JSONArray()
        val completed=(0 until confirmed.length()).map { confirmed.getString(it) }.toMutableSet()
        providerRequire(required.length()>0) { "لا توجد قناة إرسال مفعلة لهذه الرسالة." }
        val raw=row.getJSONObject("message").optString("messageText")
        providerRequire(raw.isNotBlank()) { "نص الرسالة فارغ." }
        val text=listOf(settings.optString("prefix").trim(),raw,settings.optString("suffix").trim()).filter { it.isNotEmpty() }.joinToString("\n")
        // Validate the original candidates before submitting any channel. Equivalent
        // local/international spellings share one physical operation and several API keys.
        val operationKeys=linkedMapOf<String,MutableList<String>>()
        val phones=row.optJSONArray("phones") ?: JSONArray()
        val phoneDestinations=linkedMapOf<String,String>()
        val needsPhones=(0 until required.length()).any { required.getString(it)!="whatsapp:group" }
        if(needsPhones) {
            providerRequire(phones.length()>0) { "لا يوجد رقم هاتف للرسالة؛ أضف الرقم إلى إعدادات إشعار الحساب." }
            for(i in 0 until phones.length()) {
                val candidate=phones.getString(i)
                val normalized=try { PhoneTargets.normalize(candidate) } catch(error: IllegalArgumentException) { throw ProviderOperationException(error.message ?: "رقم الهاتف غير صالح.") }
                phoneDestinations[PhoneTargets.digitsKey(candidate)]=normalized
            }
        }
        for(i in 0 until required.length()) {
            val key=required.getString(i)
            val target=if(key=="whatsapp:group") "group" else phoneDestinations[key.substringAfter(':')]
            providerRequire(target!=null) { "وجهة الرسالة لا تطابق رقم هاتف صالحاً." }
            operationKeys.getOrPut(key.substringBefore(':')+":"+target) { mutableListOf() }.add(key)
        }
        var imagePath: String?=null
        try {
            for((key,aliases) in operationKeys) {
                ensureActive();renew()
                if(aliases.all { it in completed }) continue
                deliveryAliases=aliases
                phase="sending";message="جارٍ إرسال الرسالة $id عبر ${if(key.startsWith("sms:")) "SMS" else "واتساب"}…"
                val prior=store.delivery(source,id,key)
                providerRequire(prior==null || prior.version==leaseVersion || prior.state in setOf("reserved","retryable")) { "تغيرت بيانات رسالة بدأ إرسالها؛ يلزم مراجعتها قبل تكرار الإرسال." }
                val success=if(prior?.state=="sent" || aliases.any { it in completed }) true else if(key.startsWith("sms:")) sendSms(id,key,text) else if(prior!=null && prior.state in setOf("submitted","accepted","unknown")) sendWhatsApp(id,key,JSONObject(),"/v1/messages/text") else {
                    val notification=row.getJSONObject("notification")
                    val session=awaitSession()
                    providerRequire(session.optString("state")=="connected") { "جلسة واتساب غير متصلة. افتح شاشة الربط لاستئنافها." }
                    val accountId=session.getString("accountId")
                    val destination=if(key=="whatsapp:group") groupDestination(row.optString("groupName",notification.optString("groupName")),accountId) else key.substringAfter(':')
                    val route=store.route(source,id,key,destination,accountId)
                    providerRequire(route.second==accountId) { "تغير حساب واتساب؛ استعد الحساب الذي بدأ إرسال الرسالة قبل إعادة المحاولة." }
                    val body=JSONObject().put("to",route.first).put("text",text).put("accountId",route.second)
                    val endpoint=if(notification.optBoolean("sendDocumentImage")) {
                        val voucher=VoucherData.fromMessage(row)
                        if(imagePath==null) imagePath=VoucherRenderer(this).render(voucher,settings.optString("prefix"),settings.optString("suffix")).filePath
                        val bytes=File(imagePath!!).readBytes();providerRequire(bytes.size<=5*1024*1024) { "صورة المستند تتجاوز الحد المسموح." }
                        body.put("text",VoucherData.caption(voucher,settings.optString("prefix"),settings.optString("suffix"))).put("imageBase64",Base64.encodeToString(bytes,Base64.NO_WRAP));"/v1/messages/voucher"
                    } else "/v1/messages/text"
                    sendWhatsApp(id,key,body,endpoint)
                }
                if(success) {
                    for(alias in aliases.filter { it !in completed }) {
                        val checkpoint=runCatching { api("$id/delivery",leaseBody().put("deliveryKey",alias)) }.getOrNull()
                        if(checkpoint==null || checkpoint.status !in 200..299) { phase="error";message="نجح الإرسال وتعذر تثبيت النتيجة لدى الخادم؛ ستُثبت دون إعادة الإرسال.";return false }
                        leaseRenewedAt=SystemClock.elapsedRealtime();completed.add(alias)
                    }
                }
            }
            if((0 until required.length()).all { required.getString(it) in completed }) {
                val acknowledged=runCatching { api("$id/complete",leaseBody()) }.getOrNull()
                if(acknowledged==null || acknowledged.status !in 200..299) { phase="error";message="نجح إرسال جميع القنوات وتعذر تحديث حالة الرسالة؛ ستُعاد محاولة التحديث فقط.";return false }
                store.removeIncoming(source,id);return true
            }
            store.clearFailure(source,id);return false
        } finally { if(settings.optBoolean("cleanupTemporary",true)) imagePath?.let { File(it).delete() } }
    }
    private fun sendSms(id: String,key: String,text: String): Boolean {
        var delivery=store.delivery(source,id,key)
        if(delivery?.state=="sent") return true
        if(delivery==null || delivery.state in setOf("reserved","retryable")) {
            val phone=key.substringAfter(':');providerRequire(Regex("[1-9][0-9]{7,14}").matches(phone)) { "رقم SMS غير صالح." }
            val prepared=ProviderSmsSender.prepare(this,text);renew();delivery=store.reserve(source,id,key,leaseVersion)
            beginAttempt(id,delivery.requestId)
            store.outcome(delivery.requestId,"submitted")
            try { ensureActive();ProviderSmsSender.send(this,delivery.requestId,phone,prepared) }
            catch(_: Exception) { store.outcome(delivery.requestId,"unknown","لم يتأكد قبول SMS.") }
        }
        val requestId=delivery.requestId
        val until=SystemClock.elapsedRealtime()+if(delivery.state in setOf("unknown","accepted")) 0 else 120000
        do {
            ensureActive();renew();val state=SmsStore.get(this,requestId)
            if(state!=null) {
                val status=state.status(System.currentTimeMillis())
                if(status in setOf("sent","delivered")) { store.outcome(requestId,"sent");return true }
                if(status=="failed") {
                    val safe=state.submissionFailure==null && state.sentCodes.all { it!=SmsState.PENDING && it!=SmsState.OK }
                    if(safe) cancelAttempt(id,requestId)
                    store.outcome(requestId,if(safe) "retryable" else "unknown",SmsStore.toMap(state)["message"].toString())
                    throw ProviderOperationException(SmsStore.toMap(state)["message"].toString())
                }
            }
            if(SystemClock.elapsedRealtime()>=until) break
            pause(500)
        } while(true)
        store.outcome(requestId,"unknown","لم يصل تأكيد SMS كاملاً؛ مُنع تكرار الطلب.")
        return false
    }
    private fun sendWhatsApp(id: String,key: String,body: JSONObject,endpoint: String): Boolean {
        var delivery=store.delivery(source,id,key)
        if(delivery?.state=="sent") return true
        if(delivery==null || delivery.state in setOf("reserved","retryable")) {
            providerRequire(body.optString("text").length<=4096) { "نص واتساب يتجاوز 4096 حرفاً." }
            renew();delivery=store.reserve(source,id,key,leaseVersion);body.put("requestId",delivery.requestId)
            beginAttempt(id,delivery.requestId);store.outcome(delivery.requestId,"submitted")
            try {
                ensureActive()
                val response=local(endpoint,"POST",body,60000)
                val j=runCatching { response.json() }.getOrNull()
                if(response.status !in 200..299) {
                    val error=j?.optJSONObject("error");val safe=error!=null && !error.optBoolean("statusUnknown",false) && response.status in 400..499
                    if(safe) cancelAttempt(id,delivery.requestId)
                    store.outcome(delivery.requestId,if(safe) "retryable" else "unknown",error?.optString("message").orEmpty())
                    if(safe) throw ProviderOperationException(error?.optString("message").orEmpty().ifBlank { "رفض محرك واتساب الطلب قبل إرساله." })
                } else {
                    val state=j?.optString("status").orEmpty()
                    if(state in setOf("sent","delivered","read")) { store.outcome(delivery.requestId,"sent");return true }
                    store.outcome(delivery.requestId,if(state=="accepted") "accepted" else "unknown")
                }
            } catch(error: ProviderOperationException) { throw error }
            catch(_: Exception) { store.outcome(delivery.requestId,"unknown","انقطع الاتصال بعد بدء الطلب؛ يجب التحقق قبل إعادة الإرسال.") }
        }
        val requestId=delivery.requestId
        val until=SystemClock.elapsedRealtime()+if(settings.optBoolean("verifyWhatsApp",true)) 90000 else 0
        do {
            ensureActive();renew()
            val response=runCatching { local("/v1/requests/$requestId") }.getOrNull()
            if(response?.status==200) {
                val receipt=response.json();val state=receipt.optString("status")
                if(state in setOf("sent","delivered","read")) { store.outcome(requestId,"sent");return true }
                if(state=="failed" && !receipt.optBoolean("statusUnknown",false) && receipt.optBoolean("retrySafe",true)) { cancelAttempt(id,requestId);store.outcome(requestId,"retryable",receipt.optString("message"));throw ProviderOperationException(receipt.optString("message").ifBlank { "أكد واتساب فشل الإرسال؛ يمكن إعادة المحاولة." }) }
            }
            if(SystemClock.elapsedRealtime()>=until) break
            pause(1000)
        } while(true)
        return false
    }
    private fun attemptBody(requestId: String)=leaseBody().put("requestId",requestId).put("deliveryKeys",JSONArray(deliveryAliases))
    private fun beginAttempt(id: String,requestId: String) {
        providerRequire(api("$id/begin",attemptBody(requestId)).status in 200..299) {
            "تعذر تثبيت بدء الإرسال لدى الخادم؛ لم يُرسل طلب جديد للقناة."
        }
        store.bindReservationVersion(requestId,leaseVersion)
    }
    private fun cancelAttempt(id: String,requestId: String) {
        providerRequire(api("$id/attempt-failed",attemptBody(requestId)).status in 200..299) {
            "تأكد فشل الإرسال وتعذر حفظه لدى الخادم؛ ستُراجع النتيجة قبل المحاولة التالية."
        }
    }
    private fun pause(milliseconds: Long,withRenew: Boolean=true) {
        val end=SystemClock.elapsedRealtime()+milliseconds
        while(SystemClock.elapsedRealtime()<end) { ensureActive();if(withRenew) renew();Thread.sleep((end-SystemClock.elapsedRealtime()).coerceAtMost(500).coerceAtLeast(1)) }
    }
    private fun session()=local("/v1/session").json()
    private fun awaitSession(): JSONObject {
        val deadline=SystemClock.elapsedRealtime()+30000
        var latest: JSONObject?=null
        do {
            ensureActive();renew()
            latest=runCatching { session() }.getOrNull()
            if(latest?.optString("state")=="connected") return latest
            if(!settings.optBoolean("autoReconnect") || latest?.optBoolean("requiresRelink")==true || latest!=null && !latest.optBoolean("hasSavedSession") && latest.optString("state") !in listOf("connecting","qr","pairing")) break
            if(SystemClock.elapsedRealtime()>=deadline) break
            pause(500)
        } while(true)
        return latest ?: JSONObject().put("state","disconnected")
    }
    private fun local(path: String,method: String="GET",body: JSONObject?=null,timeout: Int=15000): PetroXMessageHttp.Response {
        providerRequire(!RuntimeFiles.paused(this) && !RuntimeFiles.isStopping(this)) { "خدمة واتساب متوقفة؛ افتح شاشة الربط لاستئنافها." }
        val endpoint=RuntimeFiles.endpoint(this);providerRequire(endpoint!=null) { "خدمة واتساب غير متصلة؛ افتح شاشة الربط أولاً." }
        return PetroXMessageHttp.request("http://127.0.0.1:${endpoint!!.first}$path",method,body,localToken=RuntimeSecrets.readOrCreate(this).apiToken,timeout=timeout)
    }
    private fun groupDestination(name: String,accountId: String): String {
        return GroupTargets.resolve(local("/v1/groups").json(),name,accountId)
    }
    fun stopWork(updateMessage: Boolean=true) {
        if(!stopping.compareAndSet(false,true)) return
        if(updateMessage) { phase="stopped";message="توقف الإرسال والاتصال بخادم الرسائل." }
        running=false;runCatching { hub?.stop()?.subscribe() };worker.shutdownNow();stopSelf()
    }
    fun requestCleanup(completion: (Exception?) -> Unit) {
        try { worker.execute { val error=try { PetroXTemporaryFiles.clear(this);null } catch(error: Exception) { error };completion(error) } }
        catch(error: Exception) { completion(error) }
    }
    override fun onTimeout(startId: Int,fgsType: Int) { phase="stopped";message="أوقف Android خدمة الخلفية عند حدها؛ افتح التطبيق لاستئناف الإرسال.";stopWork(false) }
    override fun onDestroy() { stopping.set(true);running=false;worker.shutdownNow();runCatching { hub?.stop()?.subscribe() };wakeLock?.let { if(it.isHeld) it.release() };if(active===this) active=null;super.onDestroy() }
    private fun showNotification() {
        val manager=getSystemService(NotificationManager::class.java)
        if(Build.VERSION.SDK_INT>=26) manager.createNotificationChannel(NotificationChannel("petrox_messages","إرسال إشعارات PetroX",NotificationManager.IMPORTANCE_LOW))
        val open=PendingIntent.getActivity(this,601,Intent(this,MainActivity::class.java),PendingIntent.FLAG_IMMUTABLE)
        val stop=PendingIntent.getService(this,602,Intent(this,PetroXMessageService::class.java).setAction(ACTION_STOP),PendingIntent.FLAG_IMMUTABLE)
        val builder=if(Build.VERSION.SDK_INT>=26) Notification.Builder(this,"petrox_messages") else Notification.Builder(this)
        val notification=builder.setSmallIcon(R.drawable.ic_message_sender).setContentTitle("إرسال إشعارات PetroX نشط").setContentText("اتصال مستمر بالخادم لإرسال الرسائل في الخلفية.").setContentIntent(open).setOngoing(true).addAction(Notification.Action.Builder(null,"إيقاف",stop).build()).build()
        if(Build.VERSION.SDK_INT>=29) startForeground(6201,notification,ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC) else startForeground(6201,notification)
    }
    companion object {
        const val ACTION_START="com.petrox.messages.START"
        const val ACTION_STOP="com.petrox.messages.STOP"
        const val ACTION_RETRY="com.petrox.messages.RETRY"
        private val cycleOwner=AtomicReference<PetroXMessageService?>()
        @Volatile var active: PetroXMessageService?=null
        @Volatile var running=false
        @Volatile var phase="stopped"
        @Volatile var message="الإرسال متوقف."
        fun start(context: Context,action: String=ACTION_START) { val intent=Intent(context,PetroXMessageService::class.java).setAction(action);if(Build.VERSION.SDK_INT>=26) context.startForegroundService(intent) else context.startService(intent) }
    }
}
