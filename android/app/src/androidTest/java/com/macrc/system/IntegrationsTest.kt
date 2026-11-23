package com.macrc.system

import android.content.Context
import android.content.ContextWrapper
import android.os.Build
import android.service.controls.Control
import android.service.controls.actions.*
import android.service.controls.templates.RangeTemplate
import android.service.controls.templates.ToggleTemplate
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.macrc.network.MacClient
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Flow
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import java.util.function.Consumer
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.*
import org.junit.Assert.*
import org.junit.runner.RunWith

/** Instrument only an explicitly selected emulator, against the no-hardware HTTPS fixture. */
@RunWith(AndroidJUnit4::class)
class IntegrationsTest {
    private lateinit var service: MacDeviceControls
    private lateinit var client: MacClient

    @Before
    fun setup() {
        Assume.assumeTrue(
            InstrumentationRegistry.getArguments().getString("macrcFixture") == "true"
        )
        Assume.assumeTrue(Build.MODEL.startsWith("sdk_") && Build.VERSION.SDK_INT >= 33)
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val pin = InstrumentationRegistry.getArguments().getString("fixturePin") ?: ""
        Assume.assumeTrue(pin.matches(Regex("[0-9a-f]{64}")))
        client = MacClient.get(instrumentation.targetContext)
        client.save("10.0.2.2", "", 18443, pin)
        client.config.saveToken("b".repeat(64))
        val state = runBlocking { JSONObject(client.request("state").first) }
        assertEquals(
            "macRC Fixture Mac",
            state.getJSONObject("system").getJSONObject("network").getString("hostname"),
        )
        service = MacDeviceControls()
        ContextWrapper::class
            .java
            .getDeclaredMethod("attachBaseContext", Context::class.java)
            .apply { isAccessible = true }
            .invoke(service, instrumentation.targetContext)
    }

    @After
    fun teardown() {
        if (::service.isInitialized) service.onDestroy()
        if (::client.isInitialized) client.stop()
    }

    private fun first(publisher: Flow.Publisher<Control>, count: Int): List<Control> {
        val result = java.util.Collections.synchronizedList(mutableListOf<Control>())
        val ready = CountDownLatch(count)
        val error = AtomicReference<Throwable?>()
        val subscription = AtomicReference<Flow.Subscription>()
        publisher.subscribe(
            object : Flow.Subscriber<Control> {
                override fun onSubscribe(s: Flow.Subscription) {
                    subscription.set(s)
                    s.request(count.toLong())
                }

                override fun onNext(control: Control) {
                    result.add(control)
                    ready.countDown()
                }

                override fun onError(t: Throwable) {
                    error.set(t)
                    while (ready.count > 0) ready.countDown()
                }

                override fun onComplete() {}
            }
        )
        try {
            assertTrue("Provider did not emit controls", ready.await(10, TimeUnit.SECONDS))
            error.get()?.let { throw AssertionError(it) }
            return result.toList()
        } finally {
            subscription.get()?.cancel()
        }
    }

    @Test
    fun publishesAllControlsAndNativeTemplates() {
        val available = first(service.createPublisherForAllAvailable(), 5)
        assertEquals(
            setOf("lock", "sleep", "volume", "brightness", "codex"),
            available.map { it.controlId }.toSet(),
        )
        val live =
            first(
                    service.createPublisherFor(
                        mutableListOf("lock", "sleep", "volume", "brightness", "codex")
                    ),
                    5,
                )
                .associateBy { it.controlId }
        assertTrue(live.getValue("lock").controlTemplate is ToggleTemplate)
        assertTrue(live.getValue("sleep").controlTemplate is ToggleTemplate)
        assertEquals(
            45f,
            (live.getValue("volume").controlTemplate as RangeTemplate).currentValue,
            .1f,
        )
        assertEquals(
            70f,
            (live.getValue("brightness").controlTemplate as RangeTemplate).currentValue,
            .1f,
        )
        live.values.forEach {
            assertEquals(Control.STATUS_OK, it.status)
            assertTrue(it.isAuthRequired)
        }
    }

    private fun action(id: String, action: ControlAction): Int {
        val ready = CountDownLatch(1)
        val response = AtomicReference<Int>()
        service.performControlAction(
            id,
            action,
            Consumer {
                response.set(it)
                ready.countDown()
            },
        )
        assertTrue("No action callback", ready.await(15, TimeUnit.SECONDS))
        return response.get()
    }

    @Test
    fun dispatchesOnlyFixtureActionsAndReportsUnsupportedActions() {
        assertEquals(ControlAction.RESPONSE_OK, action("lock", BooleanAction("lock", true)))
        assertEquals(ControlAction.RESPONSE_OK, action("lock", BooleanAction("lock", false)))
        assertEquals(ControlAction.RESPONSE_OK, action("sleep", BooleanAction("sleep", true)))
        assertEquals(ControlAction.RESPONSE_OK, action("volume", FloatAction("volume", 55f)))
        assertEquals(
            ControlAction.RESPONSE_OK,
            action("brightness", FloatAction("brightness", 75f)),
        )
        assertEquals(ControlAction.RESPONSE_OK, action("codex", CommandAction("codex")))
        assertEquals(ControlAction.RESPONSE_UNKNOWN, action("reboot", CommandAction("reboot")))
        assertEquals(
            ControlAction.RESPONSE_UNKNOWN,
            action("volume", BooleanAction("volume", true)),
        )
        // Wake(false) is deliberately not invoked: even fixture MACs must not emit UDP.
    }
}
