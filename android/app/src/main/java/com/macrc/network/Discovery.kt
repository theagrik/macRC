package com.macrc.network

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo

class Discovery(context: Context, private val found: (String, Int) -> Unit) {
    private val manager = context.getSystemService(NsdManager::class.java)
    private val listener =
        object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(type: String) {}

            override fun onDiscoveryStopped(type: String) {}

            override fun onStartDiscoveryFailed(type: String, error: Int) {}

            override fun onStopDiscoveryFailed(type: String, error: Int) {}

            override fun onServiceLost(service: NsdServiceInfo) {}

            @Suppress("DEPRECATION")
            override fun onServiceFound(service: NsdServiceInfo) {
                manager.resolveService(
                    service,
                    object : NsdManager.ResolveListener {
                        override fun onResolveFailed(service: NsdServiceInfo, error: Int) {}

                        override fun onServiceResolved(service: NsdServiceInfo) {
                            service.host?.hostAddress?.let { found(it, service.port) }
                        }
                    },
                )
            }
        }

    fun start() {
        runCatching {
            manager.discoverServices("_macrc._tcp.", NsdManager.PROTOCOL_DNS_SD, listener)
        }
    }

    fun stop() {
        runCatching { manager.stopServiceDiscovery(listener) }
    }
}
