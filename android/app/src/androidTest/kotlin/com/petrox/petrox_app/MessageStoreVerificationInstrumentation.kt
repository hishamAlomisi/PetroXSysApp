package com.petrox.petrox_app

import android.app.Activity
import android.app.Instrumentation
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.os.Bundle
import org.json.JSONObject
import java.io.File

/** Refuses real app packages. Uses only isolated harness storage, fake credentials and no send APIs. */
class MessageStoreVerificationInstrumentation : Instrumentation() {
    override fun onCreate(arguments: Bundle?) { super.onCreate(arguments); start() }
    override fun onStart() {
        val evidence=Bundle()
        var checks=0
        fun verify(value: Boolean,detail: String) { check(value) { detail };checks++ }
        fun rejects(block: () -> Unit) {
            var rejected=false
            try { block() } catch (_: ProviderOperationException) { rejected=true }
            verify(rejected,"Invalid settings must be rejected before persistence")
        }
        val context=targetContext
        try {
            check(context.packageName=="com.petrox.voucher.verify") { "Isolated harness package required; refusing live app storage" }
            context.getSharedPreferences("petrox_message_settings",Context.MODE_PRIVATE).edit().clear().commit()
            context.getSharedPreferences("sms_receipts_v1",Context.MODE_PRIVATE).edit().clear().commit()
            val settings=PetroXMessageSettings.load(context)
            verify(!settings.getBoolean("autoStart") && !settings.getBoolean("autoReconnect"),"Fresh install does not start sending/WhatsApp")
            verify(!settings.has("cycleSeconds") && !PetroXMessageSettings.defaults().has("cycleSeconds"),"No app polling cycle setting")
            verify(settings.getInt("intervalSeconds")==5,"Default send gap")
            verify(PetroXMessageSettings.token(context).isEmpty(),"Fresh credential empty")
            val fake="ISOLATED_FIXTURE_TOKEN_NEVER_TRANSMITTED_8675309"
            val configured=PetroXMessageSettings.configure(context,mapOf("apiUrl" to "http://127.0.0.1:1/","deviceId" to "fixture-device","userId" to "fixture-user","deviceToken" to fake,"prefix" to "بداية","suffix" to "نهاية","intervalSeconds" to 7))
            verify(configured.getString("apiUrl")=="http://127.0.0.1:1","URL normalized without access")
            verify(!configured.toString().contains(fake) && !configured.has("deviceToken") && !configured.has("token"),"Configure/status settings exclude credentials")
            verify(PetroXMessageSettings.token(context)==fake,"Encrypted token decrypts")
            val persisted=context.getSharedPreferences("petrox_message_settings",Context.MODE_PRIVATE).getString("token","")!!
            verify(!persisted.contains(fake) && JSONObject(persisted).has("iv") && JSONObject(persisted).has("data"),"Token encrypted at rest")
            verify(!PetroXMessageSettings.load(context).toString().contains(fake),"Loaded settings remain credential-free")
            rejects { PetroXMessageSettings.configure(context,mapOf("intervalSeconds" to 0)) }
            verify(PetroXMessageSettings.load(context).getInt("intervalSeconds")==7,"Invalid configure preserves saved settings")
            rejects { PetroXMessageSettings.configure(context,mapOf("apiUrl" to "https://user:pass@example.test")) }
            rejects { PetroXMessageSettings.configure(context,mapOf("prefix" to "س".repeat(2001))) }
            verify(!PetroXMessageSettings.load(context).has("groups"),"Group mappings belong to API storage, not local settings")
            context.getSharedPreferences("petrox_message_settings",Context.MODE_PRIVATE).edit().putString("settings",configured.put("groups",org.json.JSONArray()).toString()).commit()
            verify(!PetroXMessageSettings.load(context).has("groups"),"Legacy local group mapping is filtered during load")
            context.deleteDatabase("petrox_messages.db")
            val path=context.getDatabasePath("petrox_messages.db").apply { parentFile!!.mkdirs() }
            SQLiteDatabase.openOrCreateDatabase(path,null).use { db ->
                db.execSQL("CREATE TABLE deliveries(source TEXT NOT NULL,message_id TEXT NOT NULL,delivery_key TEXT NOT NULL,version TEXT NOT NULL,request_id TEXT NOT NULL UNIQUE,state TEXT NOT NULL,detail TEXT NOT NULL DEFAULT '',PRIMARY KEY(source,message_id,delivery_key))")
                db.execSQL("CREATE TABLE sms_receipts(request_id TEXT PRIMARY KEY,body TEXT NOT NULL)")
                db.execSQL("CREATE TABLE failures(source TEXT NOT NULL,message_id TEXT NOT NULL,body TEXT NOT NULL,reason TEXT NOT NULL,PRIMARY KEY(source,message_id))")
                db.execSQL("INSERT INTO deliveries VALUES('migration','99','sms:967700000001','v1','legacy-request','sent','legacy detail')")
                db.version=1
            }
            val store=PetroXMessageStore.get(context)
            verify(store.readableDatabase.version==2,"v1 to v2 SQLite migration")
            verify(store.delivery("migration","99","sms:967700000001")?.requestId=="legacy-request","Migration preserves original operation ID")
            verify(store.delivery("migration","99","sms:967700000001")?.state=="sent","Migration preserves confirmed success")
            val source="fixture-source"
            fun row(id: Int,value: String)=JSONObject().put("message",JSONObject().put("id",id).put("messageText",value)).put("notification",JSONObject())
            store.enqueue(source,row(7,"old"));store.enqueue(source,row(7,"updated"));store.enqueue(source,row(2,"second"));store.enqueue("other-source",row(7,"other"))
            val incoming=store.incoming(source)
            verify(incoming.size==2,"Duplicate message IDs deduplicate within source")
            verify(incoming.first().getJSONObject("message").getInt("id")==2,"Durable queue numeric order")
            verify(incoming.last().getJSONObject("message").getString("messageText")=="updated","Updated zero-state row replaces pending snapshot")
            verify(store.incoming("other-source").single().getJSONObject("message").getString("messageText")=="other","Queue source isolation")
            val first=store.reserve(source,"7","sms:967700000001","version-one")
            verify(first.state=="reserved" && store.delivery(source,"7","sms:967700000001")==first,"Reservation persisted before submission")
            store.close()
            verify(store.delivery(source,"7","sms:967700000001")?.requestId==first.requestId,"Reservation survives helper close/reopen")
            verify(store.reserve(source,"7","sms:967700000001","version-one").requestId==first.requestId,"Reserved operation ID replays safely after restart before submission")
            store.bindReservationVersion(first.requestId,"version-one-bound")
            verify(store.delivery(source,"7","sms:967700000001")?.version=="version-one-bound","Reserved version binds to current API lease without replacing operation ID")
            store.outcome(first.requestId,"submitted")
            store.bindReservationVersion(first.requestId,"forbidden-submitted-change")
            verify(store.delivery(source,"7","sms:967700000001")?.version=="version-one-bound","Started operation content version cannot change")
            verify(store.reserve(source,"7","sms:967700000001","changed-version").requestId==first.requestId,"Submitted request never receives new ID")
            store.outcome(first.requestId,"unknown")
            verify(store.reserve(source,"7","sms:967700000001","changed-version").requestId==first.requestId,"Unknown result never resubmitted")
            store.outcome(first.requestId,"retryable","Confirmed no submission")
            val retry=store.reserve(source,"7","sms:967700000001","version-two")
            verify(retry.requestId!=first.requestId && retry.version=="version-two","Only safe retry gets a fresh ID/content version")
            store.outcome(retry.requestId,"sent")
            store.outcome(retry.requestId,"unknown","late timeout")
            verify(store.delivery(source,"7","sms:967700000001")?.state=="sent","Confirmed success cannot downgrade")
            val whatsapp=store.reserve(source,"7","whatsapp:967700000001","version-two")
            verify(whatsapp.requestId!=retry.requestId,"Channels reserve independently")
            store.outcome(whatsapp.requestId,"retryable","local validation")
            verify(store.delivery(source,"7","sms:967700000001")?.state=="sent","Other channel failure preserves SMS success")
            val route=store.route(source,"7","group:company","123456789@g.us","original-account")
            verify(store.route(source,"7","group:company","987654321@g.us","changed-account")==route,"WhatsApp route/account freeze through retries")
            verify(store.route("other-source","7","group:company","555555555@g.us","other-account").first=="555555555@g.us","Frozen route source isolation")
            store.failed(source,"7",row(7,"failed"),"Fixture failure")
            verify(store.failure(source,"7") && store.failures().size==1,"Failure durable")
            store.retryFailures()
            verify(!store.failure(source,"7"),"Retry clears failure blocker")
            verify(store.delivery(source,"7","sms:967700000001")?.state=="sent","Retry keeps confirmed channel successes")
            verify(store.route(source,"7","group:company","987654321@g.us","changed-account")==route,"Retry preserves route freeze")
            verify(store.incoming(source).size==2,"Retry keeps durable queue")
            val pending=SmsState.pending("multipart-fixture",2,System.currentTimeMillis())
            SmsStore.create(context,pending)
            SmsStore.update(context,pending.id) { it.sent(0,SmsState.OK) }
            verify(SmsStore.get(context,pending.id)?.sentParts==1,"First multipart receipt persisted")
            verify(SmsStore.get(context,pending.id)?.status(System.currentTimeMillis())=="sending","One part is not all-part success")
            SmsStore.update(context,pending.id) { it.sent(1,SmsState.OK) }
            store.close()
            val restored=SmsStore.get(context,pending.id)!!
            verify(restored.sentParts==2 && restored.status(System.currentTimeMillis())=="sent","All sent receipts persist after helper reopen")
            SmsStore.update(context,pending.id) { it.delivered(0,SmsState.OK).delivered(1,SmsState.OK) }
            verify(SmsStore.get(context,pending.id)?.status(System.currentTimeMillis())=="delivered","All delivery receipts persisted")
            SmsStore.update(context,pending.id) { it.sent(0,1).delivered(0,64) }
            verify(SmsStore.get(context,pending.id)?.status(System.currentTimeMillis())=="delivered","Duplicate final receipts do not downgrade")
            store.failed(source,"7",row(7,"failed"),"Fixture failure")
            store.removeIncoming(source,"7")
            verify(store.incoming(source).size==1 && !store.failure(source,"7"),"Completion removes queue and associated failure")
            verify(store.delivery(source,"7","sms:967700000001")?.state=="sent","Completion retains no-duplicate operation ledger")
            val corrections="corrected-records"
            fun revision(id: Int,version: String)=row(id,"corrected value").put("version",version)
            store.enqueue(corrections,revision(11,"v1"));store.failed(corrections,"11",revision(11,"v1"),"validation failure")
            store.route(corrections,"11","whatsapp:group","111111111@g.us","account-old")
            store.enqueue(corrections,revision(11,"v2"))
            verify(!store.failure(corrections,"11"),"Corrected pre-send validation failure unblocks")
            verify(store.route(corrections,"11","whatsapp:group","222222222@g.us","account-new").first=="222222222@g.us","Corrected pre-send row resets unused route")
            store.enqueue(corrections,revision(12,"v1"))
            val unused=store.reserve(corrections,"12","whatsapp:group","v1");store.outcome(unused.requestId,"retryable")
            store.failed(corrections,"12",revision(12,"v1"),"definitive pre-send rejection")
            store.route(corrections,"12","whatsapp:group","111111111@g.us","account-old")
            store.enqueue(corrections,revision(12,"v2"))
            verify(!store.failure(corrections,"12"),"Corrected definitive pre-send rejection unblocks")
            verify(store.route(corrections,"12","whatsapp:group","222222222@g.us","account-new").first=="222222222@g.us","Safe correction refreshes unused route")
            for((offset,state) in listOf("submitted","accepted","unknown","sent").withIndex()) {
                val mid=(20+offset).toString()
                store.enqueue(corrections,revision(mid.toInt(),"v1"))
                val operation=store.reserve(corrections,mid,"whatsapp:group","v1");store.outcome(operation.requestId,state)
                store.failed(corrections,mid,revision(mid.toInt(),"v1"),"external $state")
                store.route(corrections,mid,"whatsapp:group","111111111@g.us","account-old")
                store.enqueue(corrections,revision(mid.toInt(),"v2"))
                verify(store.failure(corrections,mid),"Corrected $state operation retains review blocker")
                verify(store.route(corrections,mid,"whatsapp:group","222222222@g.us","account-new").first=="111111111@g.us","Corrected $state operation preserves original route")
            }
            store.enqueue(corrections,revision(30,"v1"));store.failed(corrections,"30",revision(30,"v1"),"same revision")
            store.enqueue(corrections,revision(30,"v1"))
            verify(store.failure(corrections,"30"),"Duplicate same-revision push preserves failure state")
            PetroXMessageSettings.configure(context,mapOf("deviceToken" to ""))
            val disconnected=PetroXMessageSettings.load(context)
            verify(PetroXMessageSettings.token(context).isBlank() && !disconnected.getBoolean("autoStart") && disconnected.getString("deviceId").isEmpty(),"Disconnect clears credential/device and autoStart")
            evidence.putInt("assertions",checks)
            evidence.putBoolean("no_live_messages_submitted",true)
            evidence.putBoolean("isolated_storage",true)
            evidence.putBoolean("no_services_or_network",true)
            finish(Activity.RESULT_OK,evidence)
        } catch(error: Throwable) {
            evidence.putString("failure","${error.javaClass.simpleName}: ${error.message}")
            evidence.putInt("assertions",checks)
            finish(Activity.RESULT_CANCELED,evidence)
        }
    }
}
