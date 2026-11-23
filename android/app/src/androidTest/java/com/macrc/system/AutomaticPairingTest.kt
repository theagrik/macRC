package com.macrc.system

import android.os.Build
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.macrc.network.MacClient
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class AutomaticPairingTest {
    @Test
    fun learnsPinAndWaitsForPhoneConfirmation() = runBlocking {
        val args = InstrumentationRegistry.getArguments()
        assumeTrue(args.getString("macrcFixture") == "true" && Build.MODEL.startsWith("sdk_"))
        val pin = args.getString("fixturePin") ?: ""
        assumeTrue(pin.matches(Regex("[0-9a-f]{64}")))
        val client = MacClient.get(InstrumentationRegistry.getInstrumentation().targetContext)
        client.forget()
        try {
            withTimeout(20_000) {
                val pairing = async { client.pair("Fixture phone", "10.0.2.2", "", 18443) }
                val code = client.pairingCode.first { it.isNotEmpty() }
                assertTrue(code.matches(Regex("[0-9]{6}")))
                delay(1200)
                assertFalse(client.paired.value)
                client.pairingCodeConfirmed.value = true
                pairing.await()
                assertTrue(client.error.value, client.paired.value)
                assertEquals(pin, client.config.fingerprint)
                val state = client.state.first { it != null }
                assertEquals("macRC Fixture Mac", state?.getJSONObject("system")
                    ?.getJSONObject("network")?.getString("hostname"))
            }
        } finally {
            client.forget()
        }
    }
}
