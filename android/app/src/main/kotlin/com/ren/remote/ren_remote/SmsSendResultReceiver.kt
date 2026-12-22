package com.ren.remote.ren_remote

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Base64
import android.util.Log
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.security.KeyStore
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec

/** Reports Android's actual SMS send/delivery callback to the authenticated REN API. */
class SmsSendResultReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getStringExtra("requestId") ?: return
        val prefs = context.getSharedPreferences("ren_secure_config", Context.MODE_PRIVATE)
        val base = prefs.getString("baseUrl", null) ?: return
        val encrypted = prefs.getString("deviceToken", null) ?: return
        val status = when {
            resultCode != Activity.RESULT_OK -> "failed"
            intent.action == "com.ren.remote.SMS_DELIVERED" -> "delivered"
            else -> "submitted"
        }
        val error = if (status == "failed") "Android SMS result code $resultCode" else null
        val pending = goAsync()
        Executors.newSingleThreadExecutor().execute {
            try {
                val token = decrypt(encrypted)
                val c = URL("$base/v1/gateway/sms/$id/status").openConnection() as HttpURLConnection
                c.requestMethod = "POST"; c.setRequestProperty("Authorization", "Bearer $token"); c.setRequestProperty("Content-Type", "application/json"); c.connectTimeout = 5000; c.readTimeout = 5000; c.doOutput = true
                c.outputStream.use { it.write(JSONObject().put("status", status).put("error", error ?: "").toString().toByteArray()) }
                val code = c.responseCode; c.disconnect()
                if (code !in 200..299) Log.w("REN", "Could not report SMS result: HTTP $code")
            } catch (e: Exception) { Log.e("REN", "SMS status sync failed", e) }
            finally { pending.finish() }
        }
    }

    private fun decrypt(value: String): String {
        val bytes=Base64.decode(value,Base64.NO_WRAP); val iv=bytes.copyOfRange(0,12); val payload=bytes.copyOfRange(12,bytes.size)
        val ks=KeyStore.getInstance("AndroidKeyStore").apply{load(null)}; val key=ks.getKey("ren_device_secret",null) ?: error("Missing Android Keystore key")
        val cipher=Cipher.getInstance("AES/GCM/NoPadding"); cipher.init(Cipher.DECRYPT_MODE,key,GCMParameterSpec(128,iv)); return String(cipher.doFinal(payload),Charsets.UTF_8)
    }
}
