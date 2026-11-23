package com.macrc.network

import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress

object WakeOnLAN {
    fun send(config: Config) {
        val interfaces =
            config.network?.optJSONArray("interfaces")
                ?: throw ApiError("Pair once to learn this Mac's hardware addresses")
        val broadcasts = mutableSetOf("255.255.255.255")
        val macs = mutableSetOf<String>()
        for (i in 0 until interfaces.length()) {
            val n = interfaces.getJSONObject(i)
            n.optString("broadcast").takeIf { it.isNotEmpty() }?.let(broadcasts::add)
            n.optString("mac").takeIf { it.isNotEmpty() }?.let(macs::add)
        }
        for (host in listOf(config.primary, config.reserve)) {
            if (host.matches(Regex("(?:\\d{1,3}\\.){3}\\d{1,3}")))
                broadcasts.add(host.substringBeforeLast('.') + ".255")
        }
        var sent = false
        DatagramSocket().use { socket ->
            socket.broadcast = true
            for (mac in macs) {
                val bytes =
                    runCatching { mac.split(':').map { it.toInt(16).toByte() }.toByteArray() }
                        .getOrNull() ?: continue
                if (bytes.size != 6) continue
                val packet = ByteArray(102)
                for (i in 0..5) packet[i] = 0xff.toByte()
                repeat(16) { bytes.copyInto(packet, 6 + it * 6) }
                for (host in broadcasts) {
                    runCatching {
                        socket.send(
                            DatagramPacket(packet, packet.size, InetAddress.getByName(host), 9)
                        )
                        sent = true
                    }
                }
            }
        }
        if (!sent) throw ApiError("No wake packet could be sent")
    }
}
