package com.petrox.petrox_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Process
import android.util.Log
import java.io.File
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.ServerSocket
import java.net.URL
import java.util.concurrent.atomic.AtomicBoolean

/** Node owns a separate same-UID process, so its lifecycle cannot exit Flutter. */
class WhatsAppRuntimeService : Service() {
    private val main = Handler(Looper.getMainLooper())
    private val stopping = AtomicBoolean(false)
    @Volatile private var port = 0
    @Volatile private var credentials: RuntimeCredentials? = null
    private var ownsRuntime = false
    private var nodeThread: Thread? = null

    override fun onCreate() {
        super.onCreate()
        showNotification()
        if (!processStarted.compareAndSet(false, true)) {
            // A restart during graceful shutdown reuses the same Android PID.
            // Never initialize a second Node runtime; the original shutdown
            // finishes this process and the next start gets a fresh PID.
            stopSelf()
            return
        }
        ownsRuntime = true
        nodeThread = Thread({
            try {
                RuntimeFiles.prepare(this)
                val keys = RuntimeSecrets.readOrCreate(this)
                credentials = keys
                val root = RuntimeFiles.root(this)
                val data = File(root, "data").also { check(it.mkdirs() || it.isDirectory) }
                val cache = File(cacheDir, "whatsapp-runtime").also { check(it.mkdirs() || it.isDirectory) }
                port = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { it.localPort }
                RuntimeFiles.saveEndpoint(this, port, Process.myPid())
                val environment = arrayOf(
                    "API_TOKEN", keys.apiToken,
                    "SESSION_ENCRYPTION_KEY", keys.encryptionKey,
                    "MOBILE_DATA_DIR", data.absolutePath,
                    "MOBILE_CACHE_DIR", cache.absolutePath,
                    "MOBILE_PORT", port.toString(),
                    "MOBILE_ISOLATED_PROCESS", "1",
                    "MOBILE_AUTO_RECONNECT", if(PetroXMessageSettings.load(this).optBoolean("autoReconnect")) "1" else "0",
                    "TMPDIR", cache.absolutePath,
                    "HOME", filesDir.absolutePath,
                    "HOST", "127.0.0.1",
                    "NODE_ENV", "production",
                )
                val args = arrayOf("node", "--max-old-space-size=192", RuntimeFiles.entry(this).absolutePath)
                Log.i("MessageAppRuntime", "Starting Node24.22.1 in dedicated WhatsApp process")
                val exitCode = NativeNode.start(args, environment)
                Log.i("MessageAppRuntime", "Native Node runtime returned code=$exitCode")
            } catch (cause: Throwable) {
                Log.e("MessageAppRuntime", "Native WhatsApp runtime could not start kind=${cause.javaClass.simpleName}")
            } finally {
                RuntimeFiles.clearEndpoint(this, Process.myPid())
                // Node may never be started again in this process. Ending only
                // :whatsapp allows the next user-triggered service start to work.
                Process.killProcess(Process.myPid())
            }
        }, "WhatsApp-Node").also { it.start() }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            RuntimeFiles.setPaused(this, true)
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onTimeout(startId: Int, fgsType: Int) {
        // Android 15 dataSync services are capped at six hours per 24 hours.
        // The backend closes sockets and flushes the encrypted vault before exit.
        Log.i("MessageAppRuntime", "Android stopped the background session at its time limit")
        stopSelf()
    }

    override fun onDestroy() {
        if (ownsRuntime && stopping.compareAndSet(false, true)) {
            val pid = Process.myPid()
            RuntimeFiles.markStopping(this, pid)
            Thread({
                var connection: HttpURLConnection? = null
                try {
                    val keys = credentials
                    if (port > 0 && keys != null) {
                        connection = URL("http://127.0.0.1:$port/v1/runtime/stop").openConnection() as HttpURLConnection
                        connection.connectTimeout = 1_500
                        connection.readTimeout = 2_000
                        connection.setRequestProperty("Authorization", "Bearer ${keys.apiToken}")
                        connection.setRequestProperty("Content-Type", "application/json")
                        connection.requestMethod = "POST"
                        connection.doOutput = true
                        connection.outputStream.use { it.write("{}".toByteArray()) }
                        connection.responseCode
                    } else Process.sendSignal(pid, 15)
                } catch (_: Exception) { Process.sendSignal(pid, 15) }
                finally { connection?.disconnect() }
            }, "WhatsApp-Shutdown").start()
            // This callback runs only inside :whatsapp, never the Flutter process.
            main.postDelayed({ Process.killProcess(pid) }, 10_000)
        }
        if (Build.VERSION.SDK_INT >= 24) stopForeground(STOP_FOREGROUND_REMOVE)
        else @Suppress("DEPRECATION") stopForeground(true)
        super.onDestroy()
    }

    private fun showNotification() {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) manager.createNotificationChannel(NotificationChannel(
            CHANNEL_ID, "اتصال WhatsApp المحلي", NotificationManager.IMPORTANCE_LOW,
        ).apply { description = "يظهر أثناء تشغيل اتصال WhatsApp على هذا الهاتف." })
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val stop = PendingIntent.getService(this, 1, Intent(this, WhatsAppRuntimeService::class.java).setAction(ACTION_STOP), PendingIntent.FLAG_IMMUTABLE)
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL_ID) else @Suppress("DEPRECATION") Notification.Builder(this)
        val notification = builder.setSmallIcon(R.drawable.ic_message_sender)
            .setContentTitle("خدمة WhatsApp نشطة على الهاتف")
            .setContentText("حالة الحساب والإرسال داخل التطبيق. اضغط لفتحه أو أوقف الخدمة.")
            .setContentIntent(open).setOngoing(true)
            .addAction(Notification.Action.Builder(null, "إيقاف الخدمة", stop).build()).build()
        if (Build.VERSION.SDK_INT >= 29) startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        else startForeground(NOTIFICATION_ID, notification)
    }

    companion object {
        private const val CHANNEL_ID = "whatsapp_local_connection"
        private const val NOTIFICATION_ID = 5201
        private const val ACTION_STOP = "com.petrox.petrox_app.STOP_WHATSAPP_RUNTIME"
        private val processStarted = AtomicBoolean(false)
    }
}

