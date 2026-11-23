package com.macrc

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.macrc.network.MacClient
import com.macrc.ui.*

class MainActivity : ComponentActivity() {
    private val client by lazy { MacClient.get(this) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            MaterialTheme(
                colorScheme =
                    if (isSystemInDarkTheme())
                        darkColorScheme(
                            primary = Color(0xFF63DCC5),
                            onPrimary = Color(0xFF00382F),
                            primaryContainer = Color(0xFF005145),
                            onPrimaryContainer = Color(0xFF80F8DF),
                            background = Color(0xFF0B1118),
                            surface = Color(0xFF141E29),
                        )
                    else
                        lightColorScheme(
                            primary = Color(0xFF006B5D),
                            onPrimary = Color.White,
                            primaryContainer = Color(0xFF80F8DF),
                            onPrimaryContainer = Color(0xFF00201A),
                            background = Color(0xFFF4F7FA),
                            surface = Color(0xFFFAFCFF),
                        )
            ) {
                val paired by client.paired.collectAsStateWithLifecycle()
                var tab by remember { mutableIntStateOf(0) }
                var processes by remember { mutableStateOf(false) }
                val error by client.error.collectAsStateWithLifecycle()
                val messages = remember { SnackbarHostState() }
                LaunchedEffect(error) {
                    if (error.isNotBlank()) messages.showSnackbar(error)
                }
                Scaffold(
                    snackbarHost = { SnackbarHost(messages) },
                    bottomBar = {
                        if (paired && !processes)
                            NavigationBar {
                                listOf("Dashboard", "Trackpad", "Connection").forEachIndexed {
                                    i,
                                    label ->
                                    NavigationBarItem(
                                        selected = tab == i,
                                        onClick = { tab = i },
                                        icon = { Text(listOf("▣", "✥", "⌁")[i]) },
                                        label = { Text(label) },
                                    )
                                }
                            }
                    }
                ) { padding ->
                    Box(Modifier.padding(padding)) {
                        when {
                            !paired -> PairingScreen(client)
                            processes -> ProcessManagerScreen(client) { processes = false }
                            tab == 0 -> DashboardScreen(client) { processes = true }
                            tab == 1 -> TrackpadScreen(client)
                            else -> PairingScreen(client)
                        }
                    }
                }
            }
        }
    }

    override fun onStart() {
        super.onStart()
        client.connect()
    }

    override fun onStop() {
        super.onStop()
        client.stop()
    }
}
