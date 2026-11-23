package com.macrc.system

import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.service.controls.*
import android.service.controls.actions.*
import android.service.controls.templates.*
import androidx.annotation.RequiresApi
import com.macrc.MainActivity
import com.macrc.network.MacClient
import java.util.concurrent.Flow
import java.util.concurrent.atomic.AtomicLong
import java.util.function.Consumer
import kotlinx.coroutines.*
import org.json.JSONObject

@RequiresApi(Build.VERSION_CODES.R)
class MacDeviceControls : ControlsProviderService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val ids = listOf("lock", "sleep", "volume", "brightness", "codex")

    private fun control(
        id: String,
        data: JSONObject?,
        reachable: Boolean,
        stateless: Boolean,
    ): Control {
        val intent =
            PendingIntent.getActivity(
                this,
                0,
                Intent(this, MainActivity::class.java),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        val title =
            when (id) {
                "lock" -> "Lock / Unlock Mac"
                "sleep" -> "Sleep / Wake Mac"
                "volume" -> "Mac volume"
                "brightness" -> "Mac brightness"
                else -> "Start Codex 5h"
            }
        if (stateless)
            return Control.StatelessBuilder(id, intent)
                .setTitle(title)
                .setSubtitle("macRC")
                .setDeviceType(DeviceTypes.TYPE_REMOTE_CONTROL)
                .build()
        val hardware = data?.optJSONObject("hardware")
        val template: ControlTemplate =
            when (id) {
                "lock" ->
                    ToggleTemplate(
                        id,
                        ControlButton(hardware?.optString("status") == "locked", "Lock Mac"),
                    )
                "sleep" ->
                    ToggleTemplate(
                        id,
                        ControlButton(
                            !reachable || hardware?.optString("status") == "display_asleep",
                            "Sleep Mac",
                        ),
                    )
                "volume",
                "brightness" ->
                    RangeTemplate(
                        id,
                        0f,
                        100f,
                        ((hardware?.optDouble(id, 0.0) ?: 0.0) * 100)
                            .toFloat()
                            .takeIf { it.isFinite() }
                            ?.coerceIn(0f, 100f) ?: 0f,
                        1f,
                        "%.0f%%",
                    )
                else -> StatelessTemplate(id)
            }
        val supported =
            id !in listOf("volume", "brightness") ||
                (hardware?.has(id) == true && !hardware.isNull(id))
        val builder =
            Control.StatefulBuilder(id, intent)
                .setTitle(title)
                .setSubtitle("macRC")
                .setDeviceType(DeviceTypes.TYPE_REMOTE_CONTROL)
                .setStatus(
                    if (supported && (reachable || id == "sleep")) Control.STATUS_OK
                    else Control.STATUS_DISABLED
                )
                .setStatusText(
                    if (reachable) hardware?.optString("status") ?: "Ready"
                    else "Sleeping / Unreachable"
                )
                .setControlTemplate(template)
        if (Build.VERSION.SDK_INT >= 33) builder.setAuthRequired(true)
        return builder.build()
    }

    override fun createPublisherForAllAvailable(): Flow.Publisher<Control> = publisher(ids, true)

    override fun createPublisherFor(controlIds: MutableList<String>): Flow.Publisher<Control> =
        publisher(controlIds.filter { it in ids }, false)

    private fun publisher(selected: List<String>, stateless: Boolean) =
        Flow.Publisher<Control> { subscriber ->
            val demand = AtomicLong(0)
            var job: Job? = null
            subscriber.onSubscribe(
                object : Flow.Subscription {
                    @Synchronized
                    override fun request(n: Long) {
                        if (n <= 0) {
                            subscriber.onError(IllegalArgumentException("Positive demand required"))
                            cancel()
                            return
                        }
                        demand.updateAndGet {
                            if (Long.MAX_VALUE - it < n) Long.MAX_VALUE else it + n
                        }
                        if (job?.isActive == true) return
                        job =
                            scope.launch {
                                do {
                                    val data =
                                        if (stateless) null
                                        else
                                            runCatching {
                                                    JSONObject(
                                                        MacClient.get(this@MacDeviceControls)
                                                            .request("state")
                                                            .first
                                                    )
                                                }
                                                .getOrNull()
                                    for (id in selected) {
                                        while (demand.get() == 0L) delay(50)
                                        ensureActive()
                                        demand.decrementAndGet()
                                        subscriber.onNext(
                                            control(id, data, data != null, stateless)
                                        )
                                    }
                                    if (stateless) {
                                        subscriber.onComplete()
                                        return@launch
                                    }
                                    delay(2000)
                                } while (isActive)
                            }
                    }

                    override fun cancel() {
                        job?.cancel()
                    }
                }
            )
        }

    override fun performControlAction(
        controlId: String,
        action: ControlAction,
        consumer: Consumer<Int>,
    ) {
        scope.launch {
            val client = MacClient.get(this@MacDeviceControls)
            try {
                when {
                    controlId == "lock" && action is BooleanAction ->
                        client.request(
                            "command",
                            "POST",
                            JSONObject()
                                .put("type", "power")
                                .put("action", if (action.newState) "lock" else "unlock"),
                        )
                    controlId == "sleep" && action is BooleanAction ->
                        if (action.newState)
                            client.request(
                                "command",
                                "POST",
                                JSONObject().put("type", "power").put("action", "sleep"),
                            )
                        else client.wakeAndDisplay()
                    controlId in listOf("volume", "brightness") && action is FloatAction ->
                        client.request(
                            "command",
                            "POST",
                            JSONObject()
                                .put("type", controlId)
                                .put("value", (action.newValue / 100).coerceIn(0f, 1f)),
                        )
                    controlId == "codex" && action is CommandAction -> client.startWindow("codex")
                    else -> {
                        consumer.accept(ControlAction.RESPONSE_UNKNOWN)
                        return@launch
                    }
                }
                consumer.accept(ControlAction.RESPONSE_OK)
            } catch (_: Exception) {
                consumer.accept(ControlAction.RESPONSE_FAIL)
            }
        }
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }
}
