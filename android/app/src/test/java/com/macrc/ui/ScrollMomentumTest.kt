package com.macrc.ui

import androidx.compose.ui.geometry.Offset
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ScrollMomentumTest {
    @Test
    fun flickDecaysAlongBothAxesAndStops() {
        val model = ScrollMomentum(density = 2f)
        model.reset(0)
        repeat(12) { model.record(Offset(16f, -28f), (it + 1) * 16L) }
        val glide = model.glide(200)
        assertNotNull(glide)

        var previousDistance = Float.POSITIVE_INFINITY
        var frames = 0
        while (true) {
            val delta = glide?.step(0.016) ?: break
            assertTrue(delta.x > 0 && delta.y < 0 && delta.getDistance() < previousDistance)
            previousDistance = delta.getDistance()
            frames += 1
            assertTrue("Glide must stop", frames <= 35)
        }
        assertTrue(frames > 4)
        assertNull("A pause before release must stop momentum", model.glide(300))

        model.reset(1000)
        model.record(Offset(1f, 1f), 1016)
        assertNull("A slow scroll must not coast", model.glide(1020))
    }
}
