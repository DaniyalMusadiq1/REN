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
            if (call.method !in setOf("requestSmsPermission", "getSubscriptions", "sendSms", "configureBackend", "getBackendConfig")) { result.notImplemented(); return@setMethodCallHandler }
            if (call.method == "getSubscriptions") { result.success(getSubscriptions()); return@setMethodCallHandler }
            if (call.method == "getBackendConfig") { val p = getSharedPreferences("ren_secure_config", Context.MODE_PRIVATE); result.success(mapOf("baseUrl" to p.getString("baseUrl", ""), "configured" to !p.getString("deviceToken", null).isNullOrBlank())); return@setMethodCallHandler }
            if (call.method == "sendSms") {
                val to = call.argument<String>("to")?.trim(); val body = call.argument<String>("body")?.trim(); val subId = call.argument<Int>("subscriptionId")
                if (to.isNullOrBlank() || body.isNullOrBlank()) { result.error("INVALID", "Recipient and message are required", null); return@setMethodCallHandler }
                if (ContextCompat.checkSelfPermission(this, Manifest.permission.SEND_SMS) != PackageManager.PERMISSION_GRANTED) { result.error("PERMISSION", "SMS send permission is not granted", null); return@setMethodCallHandler }
                try { val mgr = if (subId != null && subId >= 0) SmsManager.getSmsManagerForSubscriptionId(subId) else getSystemService(SmsManager::class.java); mgr.sendTextMessage(to, null, body, null, null); result.success(mapOf("status" to "submitted")) } catch (e: Exception) { result.error("SEND_FAILED", e.message, null) }
                return@setMethodCallHandler
            }
            if (call.method == "configureBackend") {
                val base = call.argument<String>("baseUrl")?.trim()?.trimEnd('/'); val token = call.argument<String>("deviceToken")?.trim()
                if (base.isNullOrBlank() || token.isNullOrBlank() || !base.startsWith("https://")) { result.error("INVALID", "HTTPS API URL and device token are required", null); return@setMethodCallHandler }
                getSharedPreferences("ren_secure_config", Context.MODE_PRIVATE).edit().putString("baseUrl", base).putString("deviceToken", encryptSecret(token)).apply()
                result.success("Backend settings saved securely on this device."); return@setMethodCallHandler
            }
            if (call.method == "requestSmsPermission") {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M || ContextCompat.checkSelfPermission(this, Manifest.permission.RECEIVE_SMS) == PackageManager.PERMISSION_GRANTED) {
                result.success("SMS receive permission is granted. SMS delivery still requires a configured gateway backend.")
            } else {
                pendingResult = result
                ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.RECEIVE_SMS, Manifest.permission.SEND_SMS, Manifest.permission.READ_PHONE_STATE), requestCode)
            }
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

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == this.requestCode) {
            val granted = grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED }
            pendingResult?.success(if (granted) "SMS permissions granted. Gateway/backend setup is still required." else "SMS permission denied. Enable it in Android settings to use gateway SMS.")
            pendingResult = null
        }
    }
}
