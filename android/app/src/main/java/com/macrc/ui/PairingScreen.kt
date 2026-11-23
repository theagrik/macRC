package com.macrc.ui

import android.os.Build
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.macrc.network.*
import kotlinx.coroutines.launch

@Composable
fun PairingScreen(client: MacClient) {
    var primary by remember { mutableStateOf(client.config.primary) }
    var reserve by remember { mutableStateOf(client.config.reserve) }
    var port by remember { mutableStateOf(client.config.port.toString()) }
    var advanced by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    val code by client.pairingCode.collectAsStateWithLifecycle()
    val confirmed by client.pairingCodeConfirmed.collectAsStateWithLifecycle()
    val error by client.error.collectAsStateWithLifecycle()
    val paired by client.paired.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val nearby = remember { mutableStateListOf<Pair<String, Int>>() }
    DisposableEffect(Unit) {
        val discovery =
            Discovery(context) { host, p ->
                scope.launch { if (nearby.none { it.first == host }) nearby.add(host to p) }
            }
        discovery.start()
        onDispose { discovery.stop() }
    }
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Text("Connect", style = MaterialTheme.typography.headlineLarge)
        Panel("YOUR MAC. WITHIN REACH.") {
            Text(
                "Enter your Mac’s address or choose a nearby Mac. Compare the pairing code and approve on your Mac."
            )
        }
        OutlinedTextField(
            primary,
            { primary = it },
            label = { Text("Primary IP or hostname") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            reserve,
            { reserve = it },
            label = { Text("Reserve IP (optional)") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        TextButton(onClick = { advanced = !advanced }) { Text("Advanced") }
        if (advanced) {
            OutlinedTextField(
                port,
                { port = it.filter(Char::isDigit) },
                label = { Text("HTTPS port") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )
            if (paired) Text("Certificate fingerprint: ${client.config.fingerprint}")
        }
        if (nearby.isNotEmpty())
            Panel("NEARBY MACS") {
                nearby.forEach { (host, p) ->
                    TextButton({
                        primary = host
                        port = p.toString()
                    }) {
                        Text(host)
                    }
                }
            }
        if (code.isNotEmpty())
            Panel("COMPARE THE CODES") {
                Text(code, style = MaterialTheme.typography.displayMedium)
                Text("Compare this code with the Mac authorization window, then approve on both devices.")
                Button(onClick = { client.pairingCodeConfirmed.value = true }, enabled = !confirmed) {
                    Text("Codes match")
                }
            }
        if (error.isNotEmpty()) Text(error, color = MaterialTheme.colorScheme.error)
        val validAddress = primary.isNotBlank() && (port.toIntOrNull() ?: 0) in 1..65535
        if (paired) {
            OutlinedButton(
                onClick = {
                    client.save(primary, reserve, port.toInt(), client.config.fingerprint)
                    client.connect()
                },
                enabled = validAddress,
            ) { Text("Save & reconnect") }
            TextButton(onClick = client::forget) { Text("Forget this Mac") }
        } else {
            Button(
                onClick = {
                    busy = true
                    val selectedPort = port.toInt()
                    scope.launch {
                        try { client.pair(Build.MODEL, primary, reserve, selectedPort) }
                        finally { busy = false }
                    }
                },
                enabled = !busy && validAddress,
                modifier = Modifier.fillMaxWidth(),
            ) { Text(if (busy) "Waiting for Mac approval…" else "Pair with Mac") }
        }
    }
}
