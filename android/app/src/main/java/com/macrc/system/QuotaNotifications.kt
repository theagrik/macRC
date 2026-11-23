package com.macrc.system

import android.Manifest
import android.app.*
import android.content.*
import android.content.pm.PackageManager
import android.os.Build
import com.macrc.MainActivity
import com.macrc.R
import java.time.Instant
import org.json.JSONArray

class QuotaNotifications(private val context: Context) {
    fun schedule(quotas: JSONArray) {
        val prefs = context.getSharedPreferences("quota-notifications", Context.MODE_PRIVATE)
        for (i in 0 until quotas.length()) {
            val q = quotas.getJSONObject(i)
            val provider = q.optString("provider")
            val expiry =
                runCatching { Instant.parse(q.optString("expires_at")).toEpochMilli() }.getOrNull()
                    ?: continue
            if (expiry <= System.currentTimeMillis() || prefs.getLong(provider, 0) == expiry)
                continue
            val intent =
                Intent(context, QuotaResetReceiver::class.java)
                    .setAction("com.macrc.QUOTA_$provider")
                    .putExtra("provider", provider)
                    .putExtra("estimated", q.optBoolean("estimated"))
            val pending =
                PendingIntent.getBroadcast(
                    context,
                    if (provider == "codex") 1 else 2,
                    intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
            // Inexact scheduling needs no special exact-alarm entitlement and respects battery
            // policy.
            context
                .getSystemService(AlarmManager::class.java)
                .setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, expiry, pending)
            prefs.edit().putLong(provider, expiry).apply()
        }
    }
}

class QuotaResetReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (
            Build.VERSION.SDK_INT >= 33 &&
                context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                    PackageManager.PERMISSION_GRANTED
        )
            return
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(
                "quota-resets",
                "AI quota resets",
                NotificationManager.IMPORTANCE_DEFAULT,
            )
        )
        val provider = intent.getStringExtra("provider") ?: "AI"
        val open =
            PendingIntent.getActivity(
                context,
                0,
                Intent(context, MainActivity::class.java),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        manager.notify(
            if (provider == "codex") 1 else 2,
            Notification.Builder(context, "quota-resets")
                .setSmallIcon(R.drawable.ic_macrc)
                .setContentTitle("${provider.replaceFirstChar(Char::uppercase)} window reset")
                .setContentText(
                    if (intent.getBooleanExtra("estimated", true))
                        "Estimated countdown ended. Refresh to check the provider."
                    else "Your observed quota window is due to reset."
                )
                .setContentIntent(open)
                .setAutoCancel(true)
                .build(),
        )
    }
}
