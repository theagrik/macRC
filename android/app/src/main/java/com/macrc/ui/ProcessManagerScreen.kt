package com.macrc.ui

import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.unit.dp
import com.macrc.network.MacClient
import kotlinx.coroutines.delay
import org.json.JSONArray
import org.json.JSONObject

@Composable
fun ProcessManagerScreen(client: MacClient, close: () -> Unit) {
    var processes by remember { mutableStateOf(emptyList<JSONObject>()) }
    var search by remember { mutableStateOf("") }
    var sort by remember { mutableStateOf("cpu_percent") }
    var target by remember { mutableStateOf<JSONObject?>(null) }
    var error by remember { mutableStateOf("") }
    LaunchedEffect(Unit) {
        while (true) {
            try {
                processes = JSONArray(client.request("processes").first).objects()
                error = ""
            } catch (e: Exception) {
                error = e.message ?: "Could not load processes"
            }
            delay(2000)
        }
    }
    Column(
        Modifier.fillMaxSize().padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text("Processes", style = MaterialTheme.typography.headlineMedium)
            TextButton(onClick = close) { Text("Done") }
        }
        OutlinedTextField(
            search,
            { search = it },
            label = { Text("Search name, PID, user") },
            modifier = Modifier.fillMaxWidth(),
        )
        Row {
            FilterChip(sort == "cpu_percent", { sort = "cpu_percent" }, label = { Text("CPU") })
            Spacer(Modifier.width(8.dp))
            FilterChip(sort == "memory_mb", { sort = "memory_mb" }, label = { Text("Memory") })
        }
        if (error.isNotEmpty()) Text(error, color = MaterialTheme.colorScheme.error)
        LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            items(
                processes
                    .filter {
                        search.isBlank() ||
                            "${it.text("name")} ${it.text("user")} ${it.optInt("pid")}"
                                .contains(search, true)
                    }
                    .sortedByDescending { it.optDouble(sort) },
                key = { it.optInt("pid") },
            ) { p ->
                var drag by remember { mutableFloatStateOf(0f) }
                Card(
                    Modifier.fillMaxWidth().pointerInput(p.optInt("pid")) {
                        detectHorizontalDragGestures(
                            onDragEnd = {
                                if (kotlin.math.abs(drag) > 100) target = p
                                drag = 0f
                            },
                            onHorizontalDrag = { change, amount ->
                                change.consume()
                                drag += amount
                            },
                        )
                    }
                ) {
                    Column(Modifier.padding(12.dp)) {
                        Text(
                            p.text("name").substringAfterLast('/'),
                            style = MaterialTheme.typography.titleSmall,
                        )
                        Text(
                            "PID ${p.optInt("pid")} · ${p.text("user")} · %.1f%% · %.1f MB"
                                .format(p.optDouble("cpu_percent"), p.optDouble("memory_mb")),
                            style = MaterialTheme.typography.bodySmall,
                        )
                        TextButton(onClick = { target = p }) { Text("Terminate…") }
                    }
                }
            }
        }
    }
    target?.let { p ->
        AlertDialog(
            onDismissRequest = { target = null },
            title = { Text("Terminate ${p.text("name").substringAfterLast('/')}?") },
            text = { Text("Only processes owned by the Mac's login user can be terminated.") },
            confirmButton = {
                TextButton(
                    onClick = {
                        client.action(
                            "processes/${p.optInt("pid")}/kill",
                            JSONObject().put("force", false),
                        )
                        target = null
                    }
                ) {
                    Text("Kill (SIGTERM)")
                }
            },
            dismissButton = {
                Row {
                    TextButton(
                        onClick = {
                            client.action(
                                "processes/${p.optInt("pid")}/kill",
                                JSONObject().put("force", true),
                            )
                            target = null
                        }
                    ) {
                        Text("Force Kill")
                    }
                    TextButton(onClick = { target = null }) { Text("Cancel") }
                }
            },
        )
    }
}
