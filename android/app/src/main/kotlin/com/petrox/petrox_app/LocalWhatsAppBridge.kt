package com.petrox.petrox_app

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.system.Os
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

/** Flutter talks to the phone's private native gateway; no backend setup is needed. */
class LocalWhatsAppBridge(private val activity: Activity, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {
    private val context = activity.applicationContext
    private val channel = MethodChannel(messenger, "com.messageapp/local_whatsapp")
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var disposed = false
    private var permissionResult: MethodChannel.Result? = null

    init { channel.setMethodCallHandler(this) }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "ensureStarted" -> {
                val resume = call.argument<Boolean>("resume") == true
                if (activity.isFinishing || activity.isDestroyed) {
                    result.error("ACTIVITY_UNAVAILABLE", "افتح التطبيق لبدء اتصال WhatsApp المحلي.", null)
                    return
                }
                if (resume) {
                    val visible = (activity as? LifecycleOwner)?.lifecycle?.currentState
                        ?.isAtLeast(Lifecycle.State.STARTED) != false
                    if (!visible) {
                        result.error("ACTIVITY_UNAVAILABLE", "افتح التطبيق لاستئناف اتصال WhatsApp.", null)
                        return
                    }
                    try { RuntimeFiles.setPaused(context, false) }
                    catch (_: Exception) {
                        result.error("RUNTIME_START_FAILED", "تعذّر استئناف الخدمة المحلية.", null)
                        return
                    }
                }
                worker.execute {
                    try {
                        if (disposed) return@execute
                        if (RuntimeFiles.paused(context)) {
                            main.post { if (!disposed) result.error("RUNTIME_PAUSED",
                                "أُوقفت خدمة WhatsApp. اضغط بدء الاتصال لاستئنافها.", null) }
                            return@execute
                        }
                        RuntimeFiles.prepare(context)
                        val credentials = RuntimeSecrets.readOrCreate(context)
                        val deadline = SystemClock.elapsedRealtime() + 45_000
                        var requestedStart = false
                        while (!disposed && SystemClock.elapsedRealtime() < deadline) {
                            if (RuntimeFiles.paused(context)) {
                                main.post { if (!disposed) result.error("RUNTIME_PAUSED",
                                    "أُوقفت خدمة WhatsApp. اضغط بدء الاتصال لاستئنافها.", null) }
                                return@execute
                            }
                            val endpoint = RuntimeFiles.endpoint(context)
                            val stopping = RuntimeFiles.isStopping(context)
                            if (!stopping && endpoint != null && healthy(endpoint.first, credentials.apiToken)) {
                                val value = mapOf("url" to "http://127.0.0.1:${endpoint.first}", "token" to credentials.apiToken)
                                main.post { if (!disposed) result.success(value) }
                                return@execute
                            }
                            if (!requestedStart && !(stopping && endpoint != null && processAlive(endpoint.second))) {
                                requestedStart = requestServiceStart()
                                if (!requestedStart) {
                                    main.post { if (!disposed) result.error("ACTIVITY_UNAVAILABLE",
                                        "افتح شاشة التطبيق لبدء خدمة WhatsApp المحلية.", null) }
                                    return@execute
                                }
                            }
                            Thread.sleep(250)
                        }
                        main.post { if (!disposed) result.error("RUNTIME_TIMEOUT",
                            "تعذّر بدء خدمة WhatsApp على الهاتف. أعد فتح الشاشة وتحقق من الإشعار.", null) }
                    } catch (_: Exception) {
                        main.post { if (!disposed) result.error("RUNTIME_START_FAILED",
                            "تعذّر تشغيل WhatsApp المحلي أو استعادة بياناته المشفّرة.", null) }
                    }
                }
            }
            "stop" -> {
                try {
                    RuntimeFiles.setPaused(context, true)
                    result.success(context.stopService(Intent(context, WhatsAppRuntimeService::class.java)))
                } catch (_: Exception) {
                    result.error("RUNTIME_STOP_FAILED", "تعذّر إيقاف خدمة WhatsApp المحلية.", null)
                }
            }
            "requestNotificationPermission" -> requestNotificationPermission(result)
            else -> result.notImplemented()
        }
    }

    private fun requestServiceStart(): Boolean {
        val result = CompletableFuture<Boolean>()
        main.post {
            val visible = (activity as? LifecycleOwner)?.lifecycle?.currentState
                ?.isAtLeast(Lifecycle.State.STARTED) != false
            if (disposed || activity.isFinishing || activity.isDestroyed || !visible || RuntimeFiles.paused(context)) {
                result.complete(false)
                return@post
            }
            try {
                val intent = Intent(context, WhatsAppRuntimeService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) context.startForegroundService(intent)
                else context.startService(intent)
                result.complete(true)
            } catch (error: Exception) { result.completeExceptionally(error) }
        }
        return result.get(3, TimeUnit.SECONDS)
    }

    private fun processAlive(pid: Int): Boolean = try { Os.kill(pid, 0); true } catch (_: Exception) { false }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 33 || context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) {
            result.success(true)
            return
        }
        if (permissionResult != null) {
            result.error("PERMISSION_REQUEST_BUSY", "يوجد طلب إذن إشعارات قيد الانتظار.", null)
            return
        }
        if (disposed || activity.isFinishing || activity.isDestroyed) {
            result.error("ACTIVITY_UNAVAILABLE", "افتح التطبيق لطلب إذن الإشعارات.", null)
            return
        }
        permissionResult = result
        try {
            activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTIFICATION_PERMISSION)
        } catch (_: Exception) {
            permissionResult = null
            result.error("PERMISSION_REQUEST_FAILED", "تعذّر طلب إذن الإشعارات.", null)
        }
    }

    fun onPermissionResult(code: Int, results: IntArray) {
        if (code != NOTIFICATION_PERMISSION) return
        permissionResult?.success(results.isNotEmpty() && results[0] == PackageManager.PERMISSION_GRANTED)
        permissionResult = null
    }

    private fun healthy(port: Int, token: String): Boolean {
        var connection: HttpURLConnection? = null
        return try {
            connection = URL("http://127.0.0.1:$port/v1/session").openConnection() as HttpURLConnection
            connection.connectTimeout = 900
            connection.readTimeout = 900
            connection.setRequestProperty("Authorization", "Bearer $token")
            connection.requestMethod = "GET"
            connection.responseCode == 200
        } catch (_: Exception) { false }
        finally { connection?.disconnect() }
    }

    fun dispose() {
        disposed = true
        permissionResult?.error("ACTIVITY_UNAVAILABLE", "أُغلقت الشاشة أثناء طلب الإذن.", null)
        permissionResult = null
        channel.setMethodCallHandler(null)
        worker.shutdown()
    }

    companion object { private const val NOTIFICATION_PERMISSION = 8203 }
}

