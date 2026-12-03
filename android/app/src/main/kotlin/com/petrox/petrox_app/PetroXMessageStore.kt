package com.petrox.petrox_app

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import java.util.UUID

/** Durable operation reservations survive UI closure, timeouts, and failed API acknowledgements. */
class PetroXMessageStore private constructor(private val context: Context) : SQLiteOpenHelper(context,"petrox_messages.db",null,2) {
    data class Delivery(val requestId: String,val version: String,val state: String,val detail: String)
    override fun onConfigure(db: SQLiteDatabase) { db.enableWriteAheadLogging() }
    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL("CREATE TABLE deliveries(source TEXT NOT NULL,message_id TEXT NOT NULL,delivery_key TEXT NOT NULL,version TEXT NOT NULL,request_id TEXT NOT NULL UNIQUE,state TEXT NOT NULL,detail TEXT NOT NULL DEFAULT '',PRIMARY KEY(source,message_id,delivery_key))")
        db.execSQL("CREATE TABLE sms_receipts(request_id TEXT PRIMARY KEY,body TEXT NOT NULL)")
        db.execSQL("CREATE TABLE failures(source TEXT NOT NULL,message_id TEXT NOT NULL,body TEXT NOT NULL,reason TEXT NOT NULL,PRIMARY KEY(source,message_id))")
        db.execSQL("CREATE TABLE incoming(source TEXT NOT NULL,message_id TEXT NOT NULL,body TEXT NOT NULL,PRIMARY KEY(source,message_id))")
        db.execSQL("CREATE TABLE routes(source TEXT NOT NULL,message_id TEXT NOT NULL,delivery_key TEXT NOT NULL,target TEXT NOT NULL,account_id TEXT NOT NULL,PRIMARY KEY(source,message_id,delivery_key))")
    }
    override fun onUpgrade(db: SQLiteDatabase,oldVersion: Int,newVersion: Int) {
        db.execSQL("CREATE TABLE IF NOT EXISTS incoming(source TEXT NOT NULL,message_id TEXT NOT NULL,body TEXT NOT NULL,PRIMARY KEY(source,message_id))")
        db.execSQL("CREATE TABLE IF NOT EXISTS routes(source TEXT NOT NULL,message_id TEXT NOT NULL,delivery_key TEXT NOT NULL,target TEXT NOT NULL,account_id TEXT NOT NULL,PRIMARY KEY(source,message_id,delivery_key))")
    }
    @Synchronized fun route(source: String,id: String,key: String,target: String,accountId: String): Pair<String,String> {
        readableDatabase.rawQuery("SELECT target,account_id FROM routes WHERE source=? AND message_id=? AND delivery_key=?",arrayOf(source,id,key)).use { if(it.moveToFirst()) return it.getString(0) to it.getString(1) }
        writableDatabase.insertOrThrow("routes",null,ContentValues().apply { put("source",source);put("message_id",id);put("delivery_key",key);put("target",target);put("account_id",accountId) })
        return target to accountId
    }
    @Synchronized fun delivery(source: String,id: String,key: String): Delivery? = readableDatabase.rawQuery("SELECT request_id,version,state,detail FROM deliveries WHERE source=? AND message_id=? AND delivery_key=?",arrayOf(source,id,key)).use { if(it.moveToFirst()) Delivery(it.getString(0),it.getString(1),it.getString(2),it.getString(3)) else null }
    @Synchronized fun reserve(source: String,id: String,key: String,version: String): Delivery {
        val prior=delivery(source,id,key)
        // A reservation may already exist on the API when the process dies before
        // submission. Reuse its id so a restart can replay /begin safely.
        if(prior!=null && prior.state!="retryable") return prior
        val result=Delivery(UUID.randomUUID().toString(),version,"reserved","")
        writableDatabase.insertWithOnConflict("deliveries",null,ContentValues().apply { put("source",source);put("message_id",id);put("delivery_key",key);put("version",version);put("request_id",result.requestId);put("state",result.state) },SQLiteDatabase.CONFLICT_REPLACE)
        return result
    }
    @Synchronized fun bindReservationVersion(requestId: String,version: String) {
        writableDatabase.execSQL("UPDATE deliveries SET version=? WHERE request_id=? AND state='reserved'",arrayOf(version,requestId))
    }
    @Synchronized fun outcome(requestId: String,state: String,detail: String="") {
        writableDatabase.execSQL("UPDATE deliveries SET state=?,detail=? WHERE request_id=? AND state!='sent'",arrayOf(state,detail,requestId))
    }
    @Synchronized fun failed(source: String,id: String,row: JSONObject,reason: String) { writableDatabase.insertWithOnConflict("failures",null,ContentValues().apply { put("source",source);put("message_id",id);put("body",row.toString());put("reason",reason) },SQLiteDatabase.CONFLICT_REPLACE) }
    @Synchronized fun failure(source: String,id: String): Boolean = readableDatabase.rawQuery("SELECT 1 FROM failures WHERE source=? AND message_id=?",arrayOf(source,id)).use { it.moveToFirst() }
    @Synchronized fun clearFailure(source: String,id: String) { writableDatabase.delete("failures","source=? AND message_id=?",arrayOf(source,id)) }
    @Synchronized fun retryFailures() { writableDatabase.delete("failures",null,null) }
    @Synchronized fun enqueue(source: String,row: JSONObject) {
        val id=row.getJSONObject("message").get("id").toString()
        val previous=readableDatabase.rawQuery("SELECT body FROM incoming WHERE source=? AND message_id=?",arrayOf(source,id)).use { if(it.moveToFirst()) JSONObject(it.getString(0)).optString("version") else null }
        if(previous!=null && previous!=row.optString("version")) {
            val externalStarted=readableDatabase.rawQuery("SELECT 1 FROM deliveries WHERE source=? AND message_id=? AND state NOT IN ('reserved','retryable') LIMIT 1",arrayOf(source,id)).use { it.moveToFirst() }
            if(!externalStarted) { clearFailure(source,id);writableDatabase.delete("routes","source=? AND message_id=?",arrayOf(source,id)) }
        }
        writableDatabase.insertWithOnConflict("incoming",null,ContentValues().apply { put("source",source);put("message_id",id);put("body",row.toString()) },SQLiteDatabase.CONFLICT_REPLACE)
    }
    @Synchronized fun incoming(source: String): List<JSONObject> = readableDatabase.rawQuery("SELECT body FROM incoming WHERE source=? ORDER BY CAST(message_id AS INTEGER)",arrayOf(source)).use { buildList { while(it.moveToNext()) add(JSONObject(it.getString(0))) } }
    @Synchronized fun removeIncoming(source: String,id: String) { writableDatabase.delete("incoming","source=? AND message_id=?",arrayOf(source,id));clearFailure(source,id) }
    @Synchronized fun failures(): List<Map<String,Any>> = readableDatabase.rawQuery("SELECT message_id,reason,body FROM failures ORDER BY message_id",null).use { buildList { while(it.moveToNext()) add(mapOf("id" to it.getString(0),"reason" to it.getString(1),"row" to it.getString(2))) } }
    @Synchronized fun saveSms(state: SmsState) {
        val body=JSONObject().put("id",state.id).put("createdAt",state.createdAt).put("parts",state.parts).put("sent",JSONArray(state.sentCodes)).put("delivered",JSONArray(state.deliveredCodes))
        state.submissionFailure?.let { body.put("failure",it) }
        writableDatabase.insertWithOnConflict("sms_receipts",null,ContentValues().apply { put("request_id",state.id);put("body",body.toString()) },SQLiteDatabase.CONFLICT_REPLACE)
    }
    @Synchronized fun sms(id: String): SmsState? = readableDatabase.rawQuery("SELECT body FROM sms_receipts WHERE request_id=?",arrayOf(id)).use { if(!it.moveToFirst()) null else JSONObject(it.getString(0)).let { j -> val parts=j.getInt("parts"); SmsState(j.getString("id"),j.getLong("createdAt"),parts,List(parts){j.getJSONArray("sent").getInt(it)},List(parts){j.getJSONArray("delivered").getInt(it)},if(j.has("failure")) j.getString("failure") else null) } }
    companion object {
        @Volatile private var instance: PetroXMessageStore?=null
        fun get(context: Context): PetroXMessageStore = instance ?: synchronized(this) { instance ?: PetroXMessageStore(context.applicationContext).also { instance=it } }
    }
}

object PetroXMessageSettings {
    private const val PREFS="petrox_message_settings"
    private const val ALIAS="petrox.messages.device.v1"
    fun defaults()=JSONObject().put("apiUrl","").put("deviceId","").put("userId","").put("prefix","").put("suffix","").put("autoStart",false).put("autoReconnect",false).put("intervalSeconds",5).put("stopOnFailed",true).put("verifyWhatsApp",true).put("retryFailed",false).put("cleanupTemporary",true)
    @Synchronized fun load(context: Context): JSONObject {
        val result=defaults(); val raw=context.getSharedPreferences(PREFS,Context.MODE_PRIVATE).getString("settings",null)
        if(raw!=null) { val saved=JSONObject(raw); saved.keys().forEach { if(it!="groups") result.put(it,saved.get(it)) } }
        return result
    }
    private fun key(create: Boolean=false): SecretKey {
        val store=KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if(store.containsAlias(ALIAS)) return store.getKey(ALIAS,null) as SecretKey
        check(create) { "Saved device encryption key is unavailable" }
        val gen=KeyGenerator.getInstance("AES","AndroidKeyStore")
        gen.init(KeyGenParameterSpec.Builder(ALIAS,KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT).setBlockModes("GCM").setEncryptionPaddings("NoPadding").setKeySize(256).build())
        return gen.generateKey()
    }
    @Synchronized fun token(context: Context): String {
        val raw=context.getSharedPreferences(PREFS,Context.MODE_PRIVATE).getString("token",null) ?: return ""
        val body=JSONObject(raw); val cipher=Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE,key(),GCMParameterSpec(128,Base64.decode(body.getString("iv"),Base64.NO_WRAP)))
        cipher.updateAAD(ALIAS.toByteArray())
        return cipher.doFinal(Base64.decode(body.getString("data"),Base64.NO_WRAP)).toString(Charsets.UTF_8)
    }
    @Synchronized fun configure(context: Context,values: Map<*,*>): JSONObject {
        val settings=load(context)
        for(name in listOf("apiUrl","deviceId","userId","prefix","suffix")) if(values.containsKey(name)) settings.put(name,values[name]?.toString().orEmpty())
        for(name in listOf("autoStart","autoReconnect","stopOnFailed","verifyWhatsApp","retryFailed","cleanupTemporary")) if(values.containsKey(name)) settings.put(name,values[name]==true)
        for(name in listOf("intervalSeconds")) if(values.containsKey(name)) { val n=(values[name] as? Number)?.toInt() ?: 0; providerRequire(n in 1..86400) { "زمن الإرسال يجب أن يكون من 1 إلى 86400 ثانية." }; settings.put(name,n) }
        providerRequire(settings.optString("prefix").length<=2000 && settings.optString("suffix").length<=2000) { "نص البداية والنهاية يتجاوز الحد المسموح." }
        val url=settings.optString("apiUrl").trimEnd('/')
        providerRequire(url.isBlank() || java.net.URI(url).let { it.scheme in listOf("http","https") && !it.host.isNullOrEmpty() && it.userInfo==null && it.query==null && it.fragment==null }) { "عنوان API غير صالح." }
        settings.put("apiUrl",url)
        val edit=context.getSharedPreferences(PREFS,Context.MODE_PRIVATE).edit()
        if(values.containsKey("deviceToken")) {
            val value=values["deviceToken"]?.toString().orEmpty()
            if(value.isEmpty()) { edit.remove("token");settings.put("autoStart",false);settings.put("deviceId","");settings.put("userId","") }
            else { val cipher=Cipher.getInstance("AES/GCM/NoPadding");cipher.init(Cipher.ENCRYPT_MODE,key(true));cipher.updateAAD(ALIAS.toByteArray());val bytes=cipher.doFinal(value.toByteArray());edit.putString("token",JSONObject().put("iv",Base64.encodeToString(cipher.iv,Base64.NO_WRAP)).put("data",Base64.encodeToString(bytes,Base64.NO_WRAP)).toString()) }
        }
        providerRequire(edit.putString("settings",settings.toString()).commit()) { "تعذر حفظ إعدادات الرسائل." }
        return settings
    }
}
