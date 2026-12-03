package com.petrox.petrox_app

import android.content.Context
import android.util.AtomicFile
import org.json.JSONObject
import java.io.File
import java.io.RandomAccessFile
import java.security.MessageDigest

object RuntimeFiles {
    fun root(context: Context) = File(context.noBackupFilesDir, "whatsapp-runtime")
    fun entry(context: Context) = File(root(context), "code/main.cjs")
    fun descriptor(context: Context) = AtomicFile(File(root(context), "endpoint.json"))
    fun paused(context: Context) = File(root(context), "user-paused").exists()
    fun setPaused(context: Context, paused: Boolean) {
        val folder = root(context).also { check(it.mkdirs() || it.isDirectory) }
        val marker = File(folder, "user-paused")
        if (paused) check(marker.createNewFile() || marker.isFile)
        else check(!marker.exists() || marker.delete())
    }

    /** Extracts only the packaged JS after checking its build-generated SHA-256. */
    @Synchronized
    fun prepare(context: Context) {
        val root = root(context).also { check(it.mkdirs() || it.isDirectory) }
        RandomAccessFile(File(root, "code.lock"), "rw").use { lock ->
            lock.channel.lock().use { prepareLocked(context) }
        }
    }

    private fun prepareLocked(context: Context) {
        val manifest = JSONObject(context.assets.open("runtime/manifest.json").bufferedReader().use { it.readText() })
        check(manifest.getInt("schema") == 1 && manifest.getString("entry") == "main.cjs")
        val expected = manifest.getString("sha256")
        check(Regex("[0-9a-f]{64}").matches(expected))
        val target = entry(context)
        check(target.parentFile!!.mkdirs() || target.parentFile!!.isDirectory)
        if (target.isFile && digest(target.readBytes()) == expected) return
        val bytes = context.assets.open("runtime/main.cjs").use { it.readBytes() }
        check(digest(bytes) == expected) { "Packaged runtime bundle failed integrity validation" }
        val atomic = AtomicFile(target)
        val output = atomic.startWrite()
        try {
            output.write(bytes)
            atomic.finishWrite(output)
        } catch (error: Exception) {
            atomic.failWrite(output)
            throw error
        }
    }

    fun endpoint(context: Context): Pair<Int, Int>? = try {
        val data = JSONObject(descriptor(context).openRead().bufferedReader().use { it.readText() })
        val port = data.getInt("port")
        val pid = data.getInt("pid")
        if (port in 1..65535 && pid > 0) port to pid else null
    } catch (_: Exception) { null }

    fun isStopping(context: Context): Boolean = try {
        JSONObject(descriptor(context).openRead().bufferedReader().use { it.readText() }).optBoolean("stopping", false)
    } catch (_: Exception) { false }

    fun markStopping(context: Context, pid: Int) {
        val endpoint = endpoint(context)
        if (endpoint?.second == pid) saveEndpoint(context, endpoint.first, pid, true)
    }

    fun saveEndpoint(context: Context, port: Int, pid: Int, stopping: Boolean = false) {
        val file = descriptor(context)
        val output = file.startWrite()
        try {
            output.write(JSONObject().put("port", port).put("pid", pid).put("stopping", stopping)
                .toString().toByteArray(Charsets.UTF_8))
            file.finishWrite(output)
        } catch (error: Exception) {
            file.failWrite(output)
            throw error
        }
    }

    fun clearEndpoint(context: Context, pid: Int) {
        if (endpoint(context)?.second == pid) descriptor(context).delete()
    }

    private fun digest(bytes: ByteArray) = MessageDigest.getInstance("SHA-256")
        .digest(bytes).joinToString("") { "%02x".format(it.toInt() and 255) }
}

