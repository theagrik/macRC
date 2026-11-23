package com.macrc.system

import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import com.macrc.network.MacClient
import kotlinx.coroutines.*
import org.json.JSONObject

class QuickSettingsTile : TileService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override fun onStartListening() {
        super.onStartListening()
        scope.launch {
            val c = MacClient.get(this@QuickSettingsTile)
            val ready = runCatching { c.request("state") }.isSuccess
            withContext(Dispatchers.Main) {
                qsTile?.apply {
                    state =
                        if (c.config.token().isEmpty()) Tile.STATE_UNAVAILABLE
                        else if (ready) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
                    label = if (ready) "Lock Mac" else "Wake Mac"
                    updateTile()
                }
            }
        }
    }

    override fun onClick() {
        super.onClick()
        unlockAndRun {
            scope.launch {
                val c = MacClient.get(this@QuickSettingsTile)
                if (runCatching { c.request("state") }.isSuccess) {
                    runCatching {
                            c.request(
                                "command",
                                "POST",
                                JSONObject().put("type", "power").put("action", "lock"),
                            )
                        }
                        .onFailure { c.error.value = it.message ?: "Lock failed" }
                } else {
                    c.wake()
                }
                onStartListening()
            }
        }
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }
}
