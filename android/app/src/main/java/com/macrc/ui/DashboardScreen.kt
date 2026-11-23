package com.macrc.ui

import android.Manifest
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.macrc.network.MacClient
import java.time.Instant
import kotlinx.coroutines.delay
import org.json.JSONObject

@Composable
fun DashboardScreen(client: MacClient, openProcesses: () -> Unit) {
    val state by client.state.collectAsStateWithLifecycle()
    val online by client.online.collectAsStateWithLifecycle()
    val error by client.error.collectAsStateWithLifecycle()
    val system = state?.optJSONObject("system")
    val hardware = state?.optJSONObject("hardware")
    var confirm by remember { mutableStateOf<String?>(null) }
    val notificationPermission =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {}
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Text(
            system?.optJSONObject("network").text("hostname", "My Mac"),
            style = MaterialTheme.typography.headlineLarge,
        )
        Text(
            if (!online) "Sleeping / Unreachable"
            else
                when (hardware.text("status")) {
                    "ready" -> "Ready (Unlocked)"
                    "locked" -> "Locked"
                    "display_asleep" -> "Display Asleep"
                    else -> "Bridge unavailable"
                },
            color =
                if (online) MaterialTheme.colorScheme.primary
                else MaterialTheme.colorScheme.tertiary,
        )
        if (!online)
            Button(onClick = client::wake, modifier = Modifier.fillMaxWidth()) {
                Text("Wake on LAN")
            }
        if (error.isNotEmpty())
            Text(
                error,
                color = MaterialTheme.colorScheme.error,
                style = MaterialTheme.typography.bodySmall,
            )
        Box(Modifier.clickable(onClick = openProcesses)) {
            Panel("SYSTEM LOAD  ›") {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Metric("CPU", system.number("cpu_percent")?.let { "%.0f%%".format(it) } ?: "—")
                    Metric(
                        "MEMORY",
                        system.number("memory_used_gb")?.let {
                            "%.1f / %.0f GB".format(it, system.number("memory_total_gb") ?: 0)
                        } ?: "—",
                    )
                    Metric(
                        "BATTERY",
                        system.number("battery_percent")?.let { "%.0f%%".format(it) } ?: "—",
                    )
                }
                Text(
                    "${system.text("charging")} · Thermal: ${system.text("thermal", "unknown")}",
                    style = MaterialTheme.typography.bodySmall,
                )
                system.number("soc_temperature_celsius")?.let { temperature ->
                    Text(
                        "SoC average: %.1f °C".format(temperature),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Text("TOP CPU", style = MaterialTheme.typography.labelSmall)
                system?.optJSONArray("top_processes").objects().forEach { p ->
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        Text(
                            p.text("name").substringAfterLast('/').take(25),
                            style = MaterialTheme.typography.bodySmall,
                        )
                        Text(
                            "%.1f%% · %.0f MB"
                                .format(p.optDouble("cpu_percent"), p.optDouble("memory_mb")),
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                }
                Text("TOP MEMORY", style = MaterialTheme.typography.labelSmall)
                system?.optJSONArray("top_memory_processes").objects().forEach { p ->
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        Text(
                            p.text("name").substringAfterLast('/').take(25),
                            style = MaterialTheme.typography.bodySmall,
                        )
                        Text(
                            "%.0f MB".format(p.optDouble("memory_mb")),
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                }
            }
        }
        Panel("POWER") {
            if (online && hardware?.optBoolean("unlock_available") != true) {
                Text("To enable Unlock, save your login password in macRC Host Settings on the Mac.", style = MaterialTheme.typography.bodySmall)
            } else if (online && hardware?.optBoolean("accessibility") != true) {
                Text("Unlock needs macRC enabled in macOS Privacy & Security → Accessibility.", style = MaterialTheme.typography.bodySmall)
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
                listOf("lock", "unlock", "sleep").forEach { action ->
                    TextButton(
                        onClick = { confirm = action },
                        enabled =
                            online &&
                                (action != "unlock" ||
                                    hardware?.optBoolean("unlock_available") == true),
                    ) {
                        Text(action.replaceFirstChar(Char::uppercase))
                    }
                }
                TextButton(onClick = client::wake) { Text("Wake") }
            }
            Row {
                TextButton(onClick = { confirm = "reboot" }, enabled = online) { Text("Restart") }
                TextButton(onClick = { confirm = "shutdown" }, enabled = online) {
                    Text("Shut Down")
                }
            }
        }
        Panel("NOW PLAYING") {
            val media = hardware?.optJSONObject("media")
            Text(
                media.text("title").ifEmpty { "No active media" },
                style = MaterialTheme.typography.titleMedium,
            )
            Text(media.text("artist"), style = MaterialTheme.typography.bodySmall)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
                listOf(
                        "previous" to "Previous",
                        "play_pause" to
                            if (media?.optBoolean("playing") == true) "Pause" else "Play",
                        "next" to "Next",
                    )
                    .forEach { (action, label) ->
                        TextButton(
                            onClick = { client.command("media", "action" to action) },
                            enabled = online,
                        ) {
                            Text(label)
                        }
                    }
            }
        }
        Panel("AUDIO & DISPLAY") {
            LevelSlider("Volume", hardware.number("volume"), online) { v, throttle ->
                client.command(JSONObject().put("type", "volume").put("value", v), throttle)
            }
            TextButton(
                onClick = {
                    client.command("mute", "enabled" to !(hardware?.optBoolean("muted") ?: false))
                },
                enabled = online && hardware?.isNull("muted") == false,
            ) {
                Text(if (hardware?.optBoolean("muted") == true) "Unmute" else "Mute")
            }
            LevelSlider("Brightness", hardware.number("brightness"), online) { v, throttle ->
                client.command(JSONObject().put("type", "brightness").put("value", v), throttle)
            }
            DeviceSelector(
                "Output",
                hardware?.optJSONArray("output_devices").objects(),
                hardware.text("output_device"),
                online,
            ) {
                client.command("audio_device", "direction" to "output", "device" to it)
            }
            DeviceSelector(
                "Microphone",
                hardware?.optJSONArray("input_devices").objects(),
                hardware.text("input_device"),
                online,
            ) {
                client.command("audio_device", "direction" to "input", "device" to it)
            }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text("AI QUOTA CENTER", style = MaterialTheme.typography.labelMedium)
            TextButton(onClick = { client.action("quotas/refresh") }, enabled = online) {
                Text("Refresh")
            }
        }
        state?.optJSONArray("quotas").objects().forEach { quota ->
            QuotaCard(quota, online) {
                client.action("quotas/${quota.getString("provider")}/start")
            }
        }
        TextButton(
            onClick = {
                if (Build.VERSION.SDK_INT >= 33)
                    notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
            }
        ) {
            Text("Enable quota reset notifications")
        }
    }
    confirm?.let { action ->
        AlertDialog(
            onDismissRequest = { confirm = null },
            title = { Text("${action.replaceFirstChar(Char::uppercase)} this Mac?") },
            confirmButton = {
                TextButton(
                    onClick = {
                        client.command("power", "action" to action)
                        confirm = null
                    }
                ) {
                    Text("Confirm")
                }
            },
            dismissButton = { TextButton(onClick = { confirm = null }) { Text("Cancel") } },
        )
    }
}

@Composable
private fun Metric(label: String, value: String) {
    Column {
        Text(label, style = MaterialTheme.typography.labelSmall)
        Text(value, style = MaterialTheme.typography.titleMedium)
    }
}

@Composable
private fun LevelSlider(
    title: String,
    value: Double?,
    online: Boolean,
    changed: (Double, Boolean) -> Unit,
) {
    var draft by remember { mutableFloatStateOf((value ?: 0).toFloat()) }
    var editing by remember { mutableStateOf(false) }
    LaunchedEffect(value) { if (!editing) draft = (value ?: 0).toFloat() }
    Text(if (value == null) "$title · Unavailable" else title)
    Slider(
        value = draft,
        onValueChange = {
            editing = true
            draft = it
            changed(it.toDouble(), true)
        },
        onValueChangeFinished = {
            editing = false
            changed(draft.toDouble(), false)
        },
        enabled = online && value != null,
    )
}

@Composable
private fun DeviceSelector(
    title: String,
    devices: List<JSONObject>,
    selected: String,
    enabled: Boolean,
    change: (String) -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        OutlinedButton(onClick = { expanded = true }, enabled = enabled && devices.isNotEmpty()) {
            Text(
                "$title: ${devices.firstOrNull { it.text("id") == selected }.text("name", "Unavailable")}"
            )
        }
        DropdownMenu(expanded, { expanded = false }) {
            devices.forEach { d ->
                DropdownMenuItem(
                    text = { Text(d.text("name")) },
                    onClick = {
                        change(d.text("id"))
                        expanded = false
                    },
                )
            }
        }
    }
}

@Composable
private fun QuotaCard(q: JSONObject, online: Boolean, trigger: () -> Unit) {
    Panel(q.text("provider").replaceFirstChar(Char::uppercase)) {
        val groups = q.optJSONArray("groups").objects()
        if (groups.isNotEmpty()) {
            groups.forEach { group ->
                Text(group.text("name"), style = MaterialTheme.typography.titleSmall)
                QuotaWindow("5-hour limit", group.optJSONObject("five_hour"))
                QuotaWindow("Weekly limit", group.optJSONObject("weekly"))
            }
        } else {
            QuotaWindow("5-hour limit", q.optJSONObject("five_hour"))
            QuotaWindow("Weekly limit", q.optJSONObject("weekly"))
        }
        val expiry = runCatching { Instant.parse(q.text("expires_at")) }.getOrNull()
        if (expiry != null) {
            var now by remember { mutableStateOf(Instant.now()) }
            LaunchedEffect(expiry) {
                while (true) {
                    now = Instant.now()
                    delay(1000)
                }
            }
            val seconds = maxOf(0, expiry.epochSecond - now.epochSecond)
            Text(
                "${if (q.optBoolean("estimated")) "Estimated countdown" else "Window reset"}: ${seconds / 3600}h ${seconds % 3600 / 60}m ${seconds % 60}s",
                color = MaterialTheme.colorScheme.primary,
            )
        }
        if (q.text("error").isNotEmpty())
            Text(
                q.text("error"),
                color = MaterialTheme.colorScheme.error,
                style = MaterialTheme.typography.bodySmall,
            )
        Text(
            "${q.text("source")} · Observed ${timestamp(q.text("updated_at"))}",
            style = MaterialTheme.typography.labelSmall,
        )
        if (q.text("trigger_error").isNotEmpty())
            Text(q.text("trigger_error"), color = MaterialTheme.colorScheme.error)
        OutlinedButton(onClick = trigger, enabled = online && !q.optBoolean("triggering")) {
            Text(if (q.optBoolean("triggering")) "Starting…" else "Start 5h Window")
        }
    }
}

@Composable
private fun QuotaWindow(label: String, w: JSONObject?) {
    Text(
        "$label: ${w.number("remaining_percent")?.let { "%.0f%% remaining".format(it) } ?: "Unavailable"}",
        style = MaterialTheme.typography.bodySmall,
    )
    w.number("remaining_percent")?.let {
        LinearProgressIndicator(
            progress = { (it / 100).toFloat().coerceIn(0f, 1f) },
            modifier = Modifier.fillMaxWidth(),
        )
    }
    if (w != null && !w.isNull("resets_at"))
        Text(
            "Renews ${if (w.optBoolean("reset_estimated")) "about " else ""}${timestamp(w.text("resets_at"))}",
            style = MaterialTheme.typography.labelSmall,
        )
}
