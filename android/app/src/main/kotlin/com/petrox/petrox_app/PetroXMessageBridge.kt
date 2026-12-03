package com.petrox.petrox_app

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors

class PetroXMessageBridge(private val activity: Activity,messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    private val context=activity.applicationContext
    private val channel=MethodChannel(messenger,"petrox/messages")
    private val worker=Executors.newSingleThreadExecutor()
    private val main=Handler(Looper.getMainLooper())
    private var smsPermission: MethodChannel.Result?=null
    @Volatile private var disposed=false
    init {
        channel.setMethodCallHandler(this)
        main.post { runCatching { val s=PetroXMessageSettings.load(context);if(s.optBoolean("autoStart") && PetroXMessageSettings.token(context).isNotBlank()) { restoreWhatsApp(s);PetroXMessageService.start(context) } } }
    }
    override fun onMethodCall(call: MethodCall,result: MethodChannel.Result) {
        when(call.method) {
            "requestSmsPermission" -> {
                if(context.checkSelfPermission(Manifest.permission.SEND_SMS)==PackageManager.PERMISSION_GRANTED) result.success(true)
                else if(smsPermission!=null) result.error("PERMISSION_BUSY","طلب صلاحية قيد الانتظار.",null)
                else { smsPermission=result;activity.requestPermissions(arrayOf(Manifest.permission.SEND_SMS,Manifest.permission.READ_PHONE_STATE),8301) }
            }
            "start" -> runCatching { val s=PetroXMessageSettings.load(context);providerRequire(PetroXMessageSettings.token(context).isNotBlank()) { "سجّل جهاز الإرسال أولاً." };restoreWhatsApp(s);PetroXMessageService.start(context);result.success(status()) }.onFailure { result.error("START_FAILED",it.message ?: "تعذر بدء الخدمة.",null) }
            "stop" -> { PetroXMessageService.active?.stopWork();context.stopService(Intent(context,PetroXMessageService::class.java));result.success(status()) }
            "retryFailed" -> { worker.execute { try { PetroXMessageStore.get(context).retryFailures();main.post { if(!disposed) { PetroXMessageService.active?.let { PetroXMessageService.start(context,PetroXMessageService.ACTION_RETRY) };result.success(status()) } } } catch(_: Exception) { main.post { if(!disposed) result.error("RETRY_FAILED","تعذر تجهيز إعادة المحاولة.",null) } } } }
            "clearTemporary" -> {
                val completion: (Exception?) -> Unit = { error -> main.post { if(!disposed) { if(error==null) result.success(status()) else result.error("CACHE_ERROR",ProviderErrors.message(error,"تعذر حذف الملفات المؤقتة."),null) } } }
                val service=PetroXMessageService.active
                if(service!=null) service.requestCleanup(completion) else worker.execute { completion(try { PetroXTemporaryFiles.clear(context);null } catch(error: Exception) { error }) }
            }
            else -> worker.execute {
                try {
                    val output: Any?=when(call.method) {
                        "status" -> status()
                        "configure" -> {
                            val args=call.arguments as? Map<*,*> ?: emptyMap<Any,Any>()
                            val before=PetroXMessageSettings.load(context)
                            val changed=args.containsKey("deviceToken") || args["apiUrl"]?.toString()?.let { it.trimEnd('/')!=before.optString("apiUrl") }==true
                            if(changed) PetroXMessageService.active?.stopWork()
                            val saved=PetroXMessageSettings.configure(context,args)
                            if(args["deviceToken"]?.toString()?.isNotBlank()==true && PetroXMessageService.phase=="revoked") {
                                PetroXMessageService.phase="stopped";PetroXMessageService.message="تم تسجيل جهاز الإرسال؛ يمكنك بدء الإرسال."
                            }
                            if(args.containsKey("autoReconnect") && RuntimeFiles.endpoint(context)!=null && !RuntimeFiles.paused(context) && !RuntimeFiles.isStopping(context)) {
                                local("/v1/session/policy","POST",JSONObject().put("autoReconnect",saved.optBoolean("autoReconnect")))
                            }
                            if(saved.optBoolean("autoStart") && PetroXMessageSettings.token(context).isNotBlank()) main.post { if(!disposed) { restoreWhatsApp(saved);PetroXMessageService.start(context) } }
                            status()
                        }
                        "disconnect" -> {
                            PetroXMessageService.active?.stopWork();PetroXMessageSettings.configure(context,mapOf("deviceToken" to "","autoStart" to false));status()
                        }
                        "failed" -> PetroXMessageStore.get(context).failures()
                        else -> null
                    }
                    main.post { if(!disposed) { if(output==null) result.notImplemented() else result.success(output) } }
                } catch(error: Exception) { main.post { if(!disposed) result.error("MESSAGES_ERROR",ProviderErrors.message(error,"تعذر تنفيذ عملية الرسائل."),null) } }
            }
        }
    }
    private fun restoreWhatsApp(s: JSONObject) {
        if(s.optBoolean("autoReconnect") && !RuntimeFiles.paused(context)) {
            val intent=Intent(context,WhatsAppRuntimeService::class.java)
            if(Build.VERSION.SDK_INT>=26) context.startForegroundService(intent) else context.startService(intent)
        }
    }
    private fun local(path: String,method: String="GET",body: JSONObject?=null): PetroXMessageHttp.Response {
        val endpoint=RuntimeFiles.endpoint(context);providerRequire(endpoint!=null && !RuntimeFiles.paused(context) && !RuntimeFiles.isStopping(context)) { "ابدأ اتصال واتساب من شاشة الربط أولاً." }
        val result=PetroXMessageHttp.request("http://127.0.0.1:${endpoint!!.first}$path",method,body,localToken=RuntimeSecrets.readOrCreate(context).apiToken)
        providerRequire(result.status in 200..299) { "تعذر تحديث اتصال واتساب؛ تحقق من حالة الحساب." };return result
    }
    private fun status(): Map<String,Any?> {
        val settings=PetroXMessageSettings.load(context)
        val phase=PetroXMessageService.phase
        return mapOf("settings" to jsonMap(settings),"configured" to (phase!="revoked" && PetroXMessageSettings.token(context).isNotBlank()),"deviceId" to settings.optString("deviceId"),"userId" to settings.optString("userId"),"apiUrl" to settings.optString("apiUrl"),"running" to (PetroXMessageService.active!=null),"connected" to (phase in listOf("connected","claiming","sending")),"phase" to phase,"message" to PetroXMessageService.message,"lastError" to (if(phase in listOf("error","revoked")) PetroXMessageService.message else ""),"failedCount" to PetroXMessageStore.get(context).failures().size,"smsPermission" to (context.checkSelfPermission(Manifest.permission.SEND_SMS)==PackageManager.PERMISSION_GRANTED))
    }
    fun onPermissionResult(code: Int,results: IntArray) { if(code==8301) { smsPermission?.success(results.isNotEmpty() && results[0]==PackageManager.PERMISSION_GRANTED);smsPermission=null } }
    fun dispose() { disposed=true;smsPermission?.error("ACTIVITY_UNAVAILABLE","أغلقت الشاشة أثناء طلب الإذن.",null);smsPermission=null;channel.setMethodCallHandler(null);worker.shutdown() }
}

object PetroXTemporaryFiles {
    fun clear(context: android.content.Context) {
        providerRequire(!RuntimeFiles.isStopping(context)) { "انتظر انتهاء إيقاف واتساب قبل حذف الملفات المؤقتة." }
        val endpoint=RuntimeFiles.endpoint(context)
        if(endpoint!=null) {
            val response=PetroXMessageHttp.request("http://127.0.0.1:${endpoint.first}/v1/runtime/cache","POST",JSONObject(),localToken=RuntimeSecrets.readOrCreate(context).apiToken)
            providerRequire(response.status in 200..299) { "انتظر انتهاء الإرسال أو الربط الحالي ثم أعد حذف الملفات المؤقتة." }
        }
        val folder=File(context.cacheDir,"petrox-vouchers")
        if(folder.exists()) folder.listFiles()?.forEach {
            providerRequire(it.canonicalPath.startsWith(folder.canonicalPath+File.separator)) { "مسار الملف المؤقت غير صالح." }
            if(it.isFile) providerRequire(it.delete()) { "تعذر حذف ملف مؤقت." }
        }
    }
}
