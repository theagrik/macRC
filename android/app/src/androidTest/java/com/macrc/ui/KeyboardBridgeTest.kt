package com.macrc.ui

import android.os.Build
import android.view.KeyEvent
import android.view.inputmethod.EditorInfo
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Native InputConnection check with an in-memory sender; no network or host input. */
@RunWith(AndroidJUnit4::class)
class KeyboardBridgeTest {
    @Test
    fun forwardsUnicodeDeletionAndSpecialKeys() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("macrcFixture") == "true")
        assumeTrue(Build.MODEL.startsWith("sdk_"))
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val commands = mutableListOf<JSONObject>()
        instrumentation.runOnMainSync {
            val view = KeyboardBridge(instrumentation.targetContext) { commands.add(it) }
            val connection = view.onCreateInputConnection(EditorInfo())
            connection.commitText("Ω🐈", 1)
            connection.deleteSurroundingText(1, 0)
            connection.deleteSurroundingTextInCodePoints(1, 0)
            connection.sendKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DEL))
            connection.sendKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_DEL))
            connection.sendKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER))
            connection.sendKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ESCAPE))
            connection.performEditorAction(EditorInfo.IME_ACTION_DONE)
        }
        assertEquals("text", commands.first().getString("type"))
        assertEquals("Ω🐈", commands.first().getString("text"))
        assertEquals(listOf("backspace", "backspace", "backspace", "return", "escape", "return"),
            commands.drop(1).map { it.getString("key") })
        assertTrue(commands.drop(1).all { it.getString("type") == "key" })
    }
}
