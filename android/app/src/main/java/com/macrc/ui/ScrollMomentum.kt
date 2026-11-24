package com.macrc.ui

import androidx.compose.ui.geometry.Offset
import kotlin.math.exp

internal class ScrollMomentum(private val density: Float) {
    private var sampledAt = 0L
    private var velocity = Offset.Zero

    fun reset(at: Long) {
        sampledAt = at
        velocity = Offset.Zero
    }

    fun record(delta: Offset, at: Long) {
        val elapsed = (at - sampledAt) / 1000.0
        if (elapsed <= 0) return
        sampledAt = at
        if (elapsed > 0.12) {
            velocity = Offset.Zero
            return
        }
        val raw = delta / elapsed.coerceAtLeast(0.004).toFloat()
        val limit = 2400 * density
        val speed = raw.getDistance()
        val bounded = if (speed > limit) raw * (limit / speed) else raw
        val weight = (1 - exp(-elapsed / 0.035)).toFloat()
        velocity += (bounded - velocity) * weight
    }

    fun glide(at: Long): Glide? {
        if (at - sampledAt !in 0..90 || velocity.getDistance() < 120 * density) return null
        return Glide(velocity, 25 * density)
    }

    class Glide(private var velocity: Offset, private val minimumSpeed: Float) {
        private var remaining = 0.55

        fun step(elapsed: Double): Offset? {
            if (remaining <= 0 || velocity.getDistance() < minimumSpeed) return null
            val period = elapsed.coerceAtMost(remaining)
            remaining -= period
            val decay = exp(-period / 0.14).toFloat()
            val delta = velocity * (0.14f * (1 - decay))
            velocity *= decay
            return delta
        }
    }
}
