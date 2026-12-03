package com.petrox.petrox_app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var loginCredentialStore: LoginCredentialStore?=null
    private var localWhatsAppBridge: LocalWhatsAppBridge?=null
    private var messageBridge: PetroXMessageBridge?=null
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        loginCredentialStore=LoginCredentialStore(this,flutterEngine.dartExecutor.binaryMessenger)
        localWhatsAppBridge=LocalWhatsAppBridge(this,flutterEngine.dartExecutor.binaryMessenger)
        messageBridge=PetroXMessageBridge(this,flutterEngine.dartExecutor.binaryMessenger)
    }
    override fun onRequestPermissionsResult(requestCode: Int,permissions: Array<out String>,grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode,permissions,grantResults)
        localWhatsAppBridge?.onPermissionResult(requestCode,grantResults);messageBridge?.onPermissionResult(requestCode,grantResults)
    }
    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) { loginCredentialStore?.dispose();loginCredentialStore=null;localWhatsAppBridge?.dispose();localWhatsAppBridge=null;messageBridge?.dispose();messageBridge=null;super.cleanUpFlutterEngine(flutterEngine) }
}
