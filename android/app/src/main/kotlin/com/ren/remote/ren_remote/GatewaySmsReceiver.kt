package com.ren.remote.ren_remote

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.provider.Telephony
import android.telephony.SubscriptionManager
import android.util.Base64
import android.util.Log
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.security.KeyStore
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import java.util.concurrent.Executors

/** Forwards received SMS only after the user has registered this phone as an authenticated gateway. */
class GatewaySmsReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        val pending = goAsync()
        val extras: Bundle? = intent.extras
        val subscriptionId = extras?.getInt(SubscriptionManager.EXTRA_SUBSCRIPTION_INDEX, -1) ?: -1
        val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent)
        if (messages.isEmpty()) { pending.finish(); return }
        val body = messages.joinToString("") { it.messageBody ?: "" }
        val sender = messages.first().originatingAddress.orEmpty()
        val timestamp = messages.first().timestampMillis
        val rawId = "$sender|$timestamp|$body|$subscriptionId"
        val id = MessageDigest.getInstance("SHA-256").digest(rawId.toByteArray()).joinToString("") { "%02x".format(it) }
        val prefs = context.getSharedPreferences("ren_secure_config", Context.MODE_PRIVATE)
        val base = prefs.getString("baseUrl", null)
        val encrypted = prefs.getString("deviceToken", null)
        if (base.isNullOrBlank() || encrypted.isNullOrBlank()) { pending.finish(); return }
        val token = try { decrypt(encrypted) } catch (e: Exception) { Log.e("REN", "Cannot unlock gateway token", e); pending.finish(); return }
        Executors.newSingleThreadExecutor().execute {
            try {
                var done = false
                for (attempt in 0..3) {
                    try {
                        val conn = URL("$base/v1/sms/incoming").openConnection() as HttpURLConnection
                        conn.requestMethod = "POST"; conn.connectTimeout = 5000; conn.readTimeout = 7000
                        conn.setRequestProperty("Authorization", "Bearer $token"); conn.setRequestProperty("Content-Type", "application/json")
                        conn.doOutput = true
                        val data = JSONObject().put("id", id).put("from", sender).put("body", body).put("receivedAt", java.text.SimpleDateFormat("yyyy-MM-dd HH:mm:ss", java.util.Locale.US).format(java.util.Date(timestamp))).put("subscriptionId", subscriptionId).toString()
                        conn.outputStream.use { it.write(data.toByteArray(Charsets.UTF_8)) }
                        val code = conn.responseCode; conn.disconnect()
                        if (code in 200..299) { done = true; break }
                        if (code in 400..499) break
                    } catch (_: Exception) { }
                    try { Thread.sleep(1000L shl attempt) } catch (_: InterruptedException) { break }
                }
                if (!done) Log.w("REN", "Incoming SMS sync deferred/failed; local durable retry queue is not yet implemented")
            } finally { pending.finish() }
        }
    }

    private fun decrypt(value: String): String {
        val bytes = Base64.decode(value, Base64.NO_WRAP)
        val iv = bytes.copyOfRange(0, 12); val cipherText = bytes.copyOfRange(12, bytes.size)
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val key = ks.getKey("ren_device_secret", null) ?: error("Missing Android Keystore key")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
        return String(cipher.doFinal(cipherText), Charsets.UTF_8)
    }
}
