package com.petrox.petrox_app

import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

object PetroXMessageHttp {
    data class Response(val status: Int,val body: String) { fun json()=JSONObject(body); fun data()=json().optJSONObject("data") ?: JSONObject() }
    fun request(url: String,method: String="GET",body: JSONObject?=null,deviceToken: String?=null,localToken: String?=null,timeout: Int=15000): Response {
        val connection=URL(url).openConnection() as HttpURLConnection
        try {
            connection.requestMethod=method;connection.instanceFollowRedirects=false;connection.connectTimeout=timeout;connection.readTimeout=timeout
            connection.setRequestProperty("Accept","application/json")
            deviceToken?.let { connection.setRequestProperty("X-PetroX-Device-Token",it) }
            localToken?.let { connection.setRequestProperty("Authorization","Bearer $it") }
            if(body!=null) { connection.setRequestProperty("Content-Type","application/json");connection.doOutput=true;connection.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) } }
            val code=connection.responseCode
            val value=(if(code in 200..299) connection.inputStream else connection.errorStream)?.use { input ->
                val output=java.io.ByteArrayOutputStream();val buffer=ByteArray(8192)
                while(true) { val n=input.read(buffer);if(n<0) break;check(output.size()+n<=10*1024*1024);output.write(buffer,0,n) }
                output.toString("UTF-8")
            }.orEmpty()
            return Response(code,value)
        } finally { connection.disconnect() }
    }
}

fun jsonMap(value: JSONObject): Map<String,Any?> = value.keys().asSequence().associateWith { name -> jsonValue(value.opt(name)) }
fun jsonValue(value: Any?): Any? = when(value) { null,JSONObject.NULL -> null;is JSONObject -> jsonMap(value);is org.json.JSONArray -> (0 until value.length()).map { jsonValue(value.opt(it)) };else -> value }
