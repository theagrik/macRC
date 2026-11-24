package com.macrc.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.text.InputType
import android.view.KeyEvent
import android.view.inputmethod.*
import android.widget.EditText
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.*
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.macrc.network.MacClient
import kotlin.math.hypot
import kotlinx.coroutines.*
import org.json.JSONArray
import org.json.JSONObject

internal class KeyboardBridge(context: Context, private val forward: (JSONObject) -> Unit) : EditText(context) {
    constructor(context: Context, client: MacClient) : this(context, { client.command(it) })

    private fun key(name: String) = forward(JSONObject().put("type", "key").put("key", name))
    init {
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_FULLSCREEN
        setSingleLine(true)
        setText("")
    }

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection {
        val base = super.onCreateInputConnection(outAttrs)
        return object : InputConnectionWrapper(base, false) {
            override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean {
                if (!text.isNullOrEmpty()) forward(JSONObject().put("type", "text").put("text", text.toString()))
                setText("")
                return true
            }

            override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
                repeat(beforeLength.coerceIn(0, 100)) {
                    key("backspace")
                }
                return true
            }

            override fun deleteSurroundingTextInCodePoints(beforeLength: Int, afterLength: Int): Boolean {
                repeat(beforeLength.coerceIn(0, 100)) { key("backspace") }
                return true
            }

            override fun sendKeyEvent(event: KeyEvent): Boolean {
                if (event.action == KeyEvent.ACTION_DOWN)
                    when (event.keyCode) {
                        KeyEvent.KEYCODE_DEL -> key("backspace")
                        KeyEvent.KEYCODE_ENTER -> key("return")
                        KeyEvent.KEYCODE_ESCAPE -> key("escape")
                        else -> return super.sendKeyEvent(event)
                    }
                return true
            }

            override fun performEditorAction(actionCode: Int): Boolean {
                key("return")
                return true
            }
        }
    }
}

@Composable
fun TrackpadScreen(client: MacClient) {
    val context = LocalContext.current
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val online by client.online.collectAsStateWithLifecycle()
    val error by client.error.collectAsStateWithLifecycle()
    val prefs = remember { context.getSharedPreferences("trackpad", Context.MODE_PRIVATE) }
    var sensitivity by remember { mutableFloatStateOf(prefs.getFloat("sensitivity", 1f)) }
    var acceleration by remember { mutableFloatStateOf(prefs.getFloat("acceleration", .15f)) }
    var keyboard by remember { mutableStateOf(false) }
    var keyboardView by remember { mutableStateOf<KeyboardBridge?>(null) }
    val manager = context.getSystemService(InputMethodManager::class.java)
    val imeVisible = WindowInsets.ime.getBottom(LocalDensity.current) > 0

    LaunchedEffect(imeVisible) {
        if (!imeVisible) keyboard = false
    }
    LaunchedEffect(keyboard, keyboardView) {
        val view = keyboardView ?: return@LaunchedEffect
        if (keyboard) {
            view.requestFocus()
            withFrameNanos { }
            if (keyboard && view.isAttachedToWindow)
                manager.showSoftInput(view, InputMethodManager.SHOW_IMPLICIT)
        } else {
            manager.hideSoftInputFromWindow(view.windowToken, 0)
            view.clearFocus()
        }
    }
    DisposableEffect(keyboardView) {
        val view = keyboardView
        onDispose {
            view?.let {
                manager.hideSoftInputFromWindow(it.windowToken, 0)
                it.clearFocus()
            }
        }
    }
    Column(
        Modifier.fillMaxSize().imePadding().padding(18.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text("Trackpad", style = MaterialTheme.typography.headlineLarge)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(if (online) "Connected" else "Mac unreachable")
            TextButton(onClick = { keyboard = !(keyboard || imeVisible) }) {
                Text(if (keyboard || imeVisible) "Hide keyboard" else "Keyboard")
            }
        }
        Box(
            Modifier.fillMaxWidth()
                .weight(1f)
                .background(MaterialTheme.colorScheme.surface, RoundedCornerShape(26.dp))
                .pointerInput(online, sensitivity, acceleration) {
                    if (!online) return@pointerInput
                    var glideJob: Job? = null
                    val touchDensity = density
                    try {
                        awaitEachGesture {
                            val down = awaitFirstDown(requireUnconsumed = false)
                            glideJob?.cancel()
                            val momentum = ScrollMomentum(touchDensity).apply { reset(down.uptimeMillis) }
                            var eventTime = down.uptimeMillis
                            var didScroll = false
                            var previous = down.position
                            var count = 1
                            var maxCount = 1
                            var distance = 0f
                            var scrollDistance = 0f
                            var held = false
                            val hold =
                                scope.launch {
                                    delay(550)
                                    if (distance < 7 && maxCount == 1) {
                                        held = true
                                        client.command("click", "button" to "right")
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                    }
                                }
                            try {
                                do {
                                    val event = awaitPointerEvent()
                                    eventTime = event.changes.maxOf { it.uptimeMillis }
                                    val pressed = event.changes.filter { it.pressed }
                                    maxCount = maxOf(maxCount, pressed.size)
                                    if (pressed.isNotEmpty()) {
                                        val center =
                                            pressed.map { it.position }.reduce { a, b -> a + b } /
                                                pressed.size.toFloat()
                                        if (pressed.size == count) {
                                            val delta = center - previous
                                            if (pressed.size >= 2 || !didScroll)
                                                distance += hypot(delta.x, delta.y)
                                            if (distance > 7) hold.cancel()
                                            if (delta.getDistance() > 0) {
                                                if (pressed.size >= 2) {
                                                    momentum.record(delta, eventTime)
                                                    didScroll = didScroll || distance >= 7
                                                    client.command(
                                                        "scroll",
                                                        "dx" to delta.x,
                                                        "dy" to delta.y,
                                                    )
                                                    scrollDistance += hypot(delta.x, delta.y)
                                                    if (scrollDistance >= 36) {
                                                        haptic.performHapticFeedback(
                                                            HapticFeedbackType.TextHandleMove
                                                        )
                                                        scrollDistance %= 36f
                                                    }
                                                } else if (!held && !didScroll)
                                                    client.command(
                                                        "move",
                                                        "dx" to delta.x,
                                                        "dy" to delta.y,
                                                        "sensitivity" to sensitivity,
                                                        "acceleration" to acceleration,
                                                    )
                                            }
                                        } else if (pressed.size >= 2) {
                                            momentum.reset(eventTime)
                                        }
                                        previous = center
                                        count = pressed.size
                                    }
                                    event.changes.forEach { it.consume() }
                                } while (event.changes.any { it.pressed })
                                if (distance < 7 && !held) {
                                    val right = maxCount >= 2
                                    client.command("click", "button" to if (right) "right" else "left")
                                    haptic.performHapticFeedback(
                                        if (right) HapticFeedbackType.LongPress
                                        else HapticFeedbackType.TextHandleMove
                                    )
                                } else if (didScroll) {
                                    momentum.glide(eventTime)?.let { glide ->
                                        glideJob = scope.launch {
                                            sendScrollGlide(client, glide)
                                        }
                                    }
                                }
                            } finally {
                                hold.cancel()
                            }
                        }
                    } finally {
                        glideJob?.cancel()
                    }
                },
            contentAlignment = androidx.compose.ui.Alignment.Center,
        ) {
            if (!keyboard && !imeVisible) {
                Column {
                    Text("One finger to move", style = MaterialTheme.typography.titleMedium)
                    Text("Two fingers to scroll")
                    Text(
                        "Tap to click · Hold for right click",
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
            }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            OutlinedButton(
                onClick = { client.command("click", "button" to "left") },
                enabled = online,
            ) {
                Text("Left click")
            }
            OutlinedButton(
                onClick = { client.command("click", "button" to "right") },
                enabled = online,
            ) {
                Text("Right click")
            }
        }
        Row(
            Modifier.horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            listOf(
                    "Esc" to "escape",
                    "⌘ C" to "c",
                    "⌘ V" to "v",
                    "⌘ W" to "w",
                    "⌘ Q" to "q",
                    "⌘ Space" to "space",
                )
                .forEach { (label, key) ->
                    OutlinedButton(
                        onClick = {
                            client.command(
                                "key",
                                "key" to key,
                                "modifiers" to
                                    JSONArray(
                                        if (key == "escape") emptyList<String>() else listOf("cmd")
                                    ),
                            )
                        },
                        enabled = online,
                    ) {
                        Text(label)
                    }
                }
        }
        if (!keyboard && !imeVisible) {
            Text("Sensitivity %.1f×".format(sensitivity), style = MaterialTheme.typography.labelSmall)
            Slider(
                sensitivity,
                { sensitivity = it },
                valueRange = .1f..5f,
                onValueChangeFinished = { prefs.edit().putFloat("sensitivity", sensitivity).apply() },
            )
            Text("Acceleration", style = MaterialTheme.typography.labelSmall)
            Slider(
                acceleration,
                { acceleration = it },
                valueRange = 0f..2f,
                onValueChangeFinished = { prefs.edit().putFloat("acceleration", acceleration).apply() },
            )
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                TextButton(
                    onClick = {
                        val clipboard = context.getSystemService(ClipboardManager::class.java)
                        clipboard.primaryClip?.getItemAt(0)?.coerceToText(context)?.let {
                            client.action("clipboard", JSONObject().put("text", it.toString()))
                        }
                    }
                ) {
                    Text("Push clipboard")
                }
                TextButton(
                    onClick = {
                        scope.launch {
                            try {
                                val (text, _) = client.request("clipboard")
                                context
                                    .getSystemService(ClipboardManager::class.java)
                                    .setPrimaryClip(
                                        ClipData.newPlainText(
                                            "Mac clipboard",
                                            JSONObject(text).optString("text"),
                                        )
                                    )
                            } catch (e: Exception) {
                                client.error.value = e.message ?: "Clipboard unavailable"
                            }
                        }
                    }
                ) {
                    Text("Pull clipboard")
                }
            }
        }
        AndroidView(
            factory = { KeyboardBridge(it, client).also { keyboardView = it } },
            modifier = Modifier.size(1.dp).alpha(0f),
        )
        if (error.isNotEmpty())
            Text(
                error,
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.error,
            )
    }
}

private suspend fun sendScrollGlide(client: MacClient, glide: ScrollMomentum.Glide) {
    var previousFrame = System.nanoTime()
    while (client.online.value) {
        delay(16)
        if (!client.online.value) break
        val now = System.nanoTime()
        val elapsed = (now - previousFrame) / 1_000_000_000.0
        // A suspended or blocked UI must not send a catch-up jump.
        if (elapsed >= 0.08) break
        val delta = glide.step(elapsed) ?: break
        previousFrame = now
        client.command("scroll", "dx" to delta.x, "dy" to delta.y)
    }
}
