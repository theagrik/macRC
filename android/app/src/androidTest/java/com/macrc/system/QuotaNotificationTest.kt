package com.macrc.system

import android.Manifest
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.time.Instant
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/** No network, provider, hardware or Wake calls. Explicitly select the disposable emulator. */
@RunWith(AndroidJUnit4::class)
class QuotaNotificationTest {
    @Test
    fun scheduledResetPostsActualNotification() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("macrcFixture") == "true")
        assumeTrue(Build.MODEL.startsWith("sdk_") && Build.VERSION.SDK_INT >= 33)
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val permission = Manifest.permission.POST_NOTIFICATIONS
        assumeTrue(context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED)
        val manager = context.getSystemService(NotificationManager::class.java)
        val prefs = context.getSharedPreferences("quota-notifications", Context.MODE_PRIVATE)
        val oldExpiry = prefs.getLong("codex", 0)
        val alarm = PendingIntent.getBroadcast(context, 1,
            Intent(context, QuotaResetReceiver::class.java).setAction("com.macrc.QUOTA_codex"),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        try {
            manager.cancel(1)
            val expiry = Instant.now().plusSeconds(5)
            QuotaNotifications(context).schedule(JSONArray().put(JSONObject()
                .put("provider", "codex").put("expires_at", expiry.toString()).put("estimated", true)))
            assertEquals(expiry.toEpochMilli(), prefs.getLong("codex", 0))
            val deadline = SystemClock.elapsedRealtime() + 150_000
            var notification: Notification? = null
            while (SystemClock.elapsedRealtime() < deadline) {
                notification = manager.activeNotifications.firstOrNull { it.id == 1 }?.notification
                if (notification != null) break
                SystemClock.sleep(250)
            }
            assertNotNull("Android did not deliver the scheduled reset alarm", notification)
            assertEquals("Codex window reset", notification!!.extras.getString(Notification.EXTRA_TITLE))
            assertEquals("Estimated countdown ended. Refresh to check the provider.",
                notification.extras.getString(Notification.EXTRA_TEXT))
            assertNotNull(notification.contentIntent)
            assertEquals("quota-resets", notification.channelId)
        } finally {
            context.getSystemService(AlarmManager::class.java).cancel(alarm)
            manager.cancel(1)
            if (oldExpiry == 0L) prefs.edit().remove("codex").commit()
            else prefs.edit().putLong("codex", oldExpiry).commit()
        }
    }
}
