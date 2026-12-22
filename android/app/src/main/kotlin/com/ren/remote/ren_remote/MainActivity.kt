package com.ren.remote.ren_remote

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import android.telephony.SmsManager
import android.telephony.SubscriptionManager
import android.content.Context
import android.content.IntentFilter
import android.content.BroadcastReceiver
import android.content.Intent
import android.app.PendingIntent
import android.app.Activity
import android.util.Base64
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.spec.GCMParameterSpec
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties

class MainActivity : FlutterActivity() {
    private val channelName = "com.ren.remote/sms"
    private val requestCode = 7412
    private var pendingResult: MethodChannel.Result? = null
    private val executor = Executors.newSingleThreadExecutor()
    private var smsReceiver: BroadcastReceiver? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName).setMethodCallHandler { call, result ->
            if (call.method !in setOf("requestSmsPermission", "getSubscriptions", "sendSms", "configureBackend", "getBackendConfig", "processQueuedSms")) { result.notImplemented(); return@setMethodCallHandler }
            if (call.method == "getSubscriptions") { result.success(getSubscriptions()); return@setMethodCallHandler }
            if (call.method == "getBackendConfig") { val p = getSharedPreferences("ren_secure_config", Context.MODE_PRIVATE); val saved=p.getString("deviceToken",null); result.success(mapOf("baseUrl" to p.getString("baseUrl", ""), "configured" to !saved.isNullOrBlank(), "deviceToken" to if(saved.isNullOrBlank()) null else try{decryptSecret(saved)}catch(_:Exception){null}, "role" to p.getString("role", ""), "gatewayId" to p.getString("gatewayId", ""))); return@setMethodCallHandler }
            if (call.method == "sendSms") {
                val to = call.argument<String>("to")?.trim(); val body = call.argument<String>("body")?.trim(); val subId = call.argument<Int>("subscriptionId")
                if (to.isNullOrBlank() || body.isNullOrBlank()) { result.error("INVALID", "Recipient and message are required", null); return@setMethodCallHandler }
                if (ContextCompat.checkSelfPermission(this, Manifest.permission.SEND_SMS) != PackageManager.PERMISSION_GRANTED) { result.error("PERMISSION", "SMS send permission is not granted", null); return@setMethodCallHandler }
                try { val mgr = if (subId != null && subId >= 0) SmsManager.getSmsManagerForSubscriptionId(subId) else getSystemService(SmsManager::class.java); mgr.sendTextMessage(to, null, body, null, null); result.success(mapOf("status" to "submitted")) } catch (e: Exception) { result.error("SEND_FAILED", e.message, null) }
                return@setMethodCallHandler
            }
            if (call.method == "processQueuedSms") {
                val p = getSharedPreferences("ren_secure_config", Context.MODE_PRIVATE)
                val base = p.getString("baseUrl", "") ?: ""; val encrypted = p.getString("deviceToken", "") ?: ""
                if (base.isBlank() || encrypted.isBlank()) { result.error("NOT_CONFIGURED", "Register this gateway first", null); return@setMethodCallHandler }
                val token = try { decryptSecret(encrypted) } catch (e: Exception) { result.error("TOKEN", "Could not unlock gateway token", null); return@setMethodCallHandler }
                executor.execute {
                    try {
                        val conn = URL("$base/v1/gateway/sms/next").openConnection() as HttpURLConnection
                        conn.requestMethod = "GET"; conn.setRequestProperty("Authorization", "Bearer $token"); conn.connectTimeout = 5000; conn.readTimeout = 7000
                        val response = conn.inputStream.bufferedReader().use { it.readText() }; conn.disconnect()
                        val request = JSONObject(response).optJSONObject("request")
                        if (request == null) { runOnUiThread { result.success(mapOf("processed" to false)) }; return@execute }
                        val reqId = request.getString("id"); val to = request.getString("to_number"); val body = request.getString("body")
                        try {
                            if (ContextCompat.checkSelfPermission(this, Manifest.permission.SEND_SMS) != PackageManager.PERMISSION_GRANTED) error("SMS send permission denied")
                            val sms = getSystemService(SmsManager::class.java)
                            val sent = PendingIntent.getBroadcast(this, reqId.hashCode(), Intent(this, SmsSendResultReceiver::class.java).setAction("com.ren.remote.SMS_SENT").putExtra("requestId",reqId), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                            val delivered = PendingIntent.getBroadcast(this, reqId.hashCode()+1, Intent(this, SmsSendResultReceiver::class.java).setAction("com.ren.remote.SMS_DELIVERED").putExtra("requestId",reqId), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                            val parts = sms.divideMessage(body)
                            if (parts.size == 1) sms.sendTextMessage(to, null, body, sent, delivered)
                            else sms.sendMultipartTextMessage(to, null, parts, ArrayList(parts.indices.map { i -> PendingIntent.getBroadcast(this, reqId.hashCode()+10+i, Intent(this,SmsSendResultReceiver::class.java).setAction("com.ren.remote.SMS_SENT").putExtra("requestId",reqId),PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE) }), ArrayList(parts.indices.map { i -> PendingIntent.getBroadcast(this, reqId.hashCode()+100+i, Intent(this,SmsSendResultReceiver::class.java).setAction("com.ren.remote.SMS_DELIVERED").putExtra("requestId",reqId),PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE) }))
                            runOnUiThread { result.success(mapOf("processed" to true, "status" to "handed_to_android")) }
                        } catch (e: Exception) {
                            reportSmsStatus(base, token, reqId, "failed", e.message)
                            runOnUiThread { result.success(mapOf("processed" to true, "status" to "failed", "error" to e.message)) }
                        }
                    } catch (e: Exception) { runOnUiThread { result.error("NETWORK", e.message, null) } }
                }
                return@setMethodCallHandler
            }
            if (call.method == "configureBackend") {
                val base = call.argument<String>("baseUrl")?.trim()?.trimEnd('/'); val token = call.argument<String>("deviceToken")?.trim()
                if (base.isNullOrBlank() || token.isNullOrBlank() || !base.startsWith("https://")) { result.error("INVALID", "HTTPS API URL and device token are required", null); return@setMethodCallHandler }
                val prefs=getSharedPreferences("ren_secure_config", Context.MODE_PRIVATE)
                prefs.edit().putString("baseUrl", base).putString("deviceToken", encryptSecret(token)).putString("role",call.argument<String>("role")?:"").putString("gatewayId",call.argument<String>("gatewayId")?:prefs.getString("gatewayId", "")).apply()
                result.success("Backend settings saved securely on this device."); return@setMethodCallHandler
            }
            if (call.method == "requestSmsPermission") {
                val required = arrayOf(Manifest.permission.RECEIVE_SMS, Manifest.permission.SEND_SMS, Manifest.permission.READ_PHONE_STATE)
                val missing = required.filter { ContextCompat.checkSelfPermission(this, it) != PackageManager.PERMISSION_GRANTED }
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M || missing.isEmpty()) result.success("SMS permissions granted")
                else { pendingResult = result; ActivityCompat.requestPermissions(this, missing.toTypedArray(), requestCode) }
            }
        }
    }

    private fun getSubscriptions(): List<Map<String, Any?>> {
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_PHONE_STATE) != PackageManager.PERMISSION_GRANTED) return emptyList()
        return try { (getSystemService(Context.TELEPHONY_SUBSCRIPTION_SERVICE) as SubscriptionManager).activeSubscriptionInfoList.orEmpty().map { mapOf("subscriptionId" to it.subscriptionId, "slotIndex" to it.simSlotIndex, "carrierName" to it.carrierName?.toString(), "number" to it.number) } } catch (_: Exception) { emptyList() }
    }

    private fun encryptSecret(value: String): String {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (!ks.containsAlias("ren_device_secret")) {
            val kg = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            kg.init(KeyGenParameterSpec.Builder("ren_device_secret", KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT).setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
            kg.generateKey()
        }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding"); cipher.init(Cipher.ENCRYPT_MODE, ks.getKey("ren_device_secret", null) as java.security.Key)
        val encrypted = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(cipher.iv + encrypted, Base64.NO_WRAP)
    }

    private fun decryptSecret(value: String): String {
        val bytes = Base64.decode(value, Base64.NO_WRAP); val iv = bytes.copyOfRange(0,12); val ciphertext=bytes.copyOfRange(12,bytes.size)
        val ks=KeyStore.getInstance("AndroidKeyStore").apply { load(null) }; val key=ks.getKey("ren_device_secret",null) ?: error("Missing key")
        val cipher=Cipher.getInstance("AES/GCM/NoPadding"); cipher.init(Cipher.DECRYPT_MODE,key, GCMParameterSpec(128,iv)); return String(cipher.doFinal(ciphertext),Charsets.UTF_8)
    }
    internal fun reportSmsStatus(base:String, token:String, id:String, status:String, error:String?) {
        val c=URL("$base/v1/gateway/sms/$id/status").openConnection() as HttpURLConnection
        c.requestMethod="POST"; c.setRequestProperty("Authorization","Bearer $token"); c.setRequestProperty("Content-Type","application/json"); c.connectTimeout=5000; c.readTimeout=5000; c.doOutput=true
        c.outputStream.use { it.write(JSONObject().put("status",status).put("error",error ?: "").toString().toByteArray()) }; c.responseCode; c.disconnect()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == this.requestCode) {
            val granted = grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED }
            pendingResult?.success(if (granted) "SMS permissions granted. Gateway/backend setup is still required." else "SMS permission denied. Enable it in Android settings to use gateway SMS.")
            pendingResult = null
        }
    }
}
