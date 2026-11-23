package com.macrc.network

import java.security.MessageDigest
import java.security.cert.CertificateException
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import org.junit.Assert.*
import org.junit.Test

class PinnedTrustManagerTest {
    private fun cert(): X509Certificate =
        javaClass.classLoader!!.getResourceAsStream("mac-cert.pem").use {
            CertificateFactory.getInstance("X.509").generateCertificate(it) as X509Certificate
        }

    @Test
    fun acceptsOnlyThePinnedLeaf() {
        val c = cert()
        val pin =
            MessageDigest.getInstance("SHA-256").digest(c.encoded).joinToString("") {
                "%02x".format(it.toInt() and 255)
            }
        PinnedTrustManager(pin).checkServerTrusted(arrayOf(c), "ECDSA")
    }

    @Test
    fun rejectsMismatchedPin() {
        assertThrows(CertificateException::class.java) {
            PinnedTrustManager("0".repeat(64)).checkServerTrusted(arrayOf(cert()), "ECDSA")
        }
    }

    @Test
    fun rejectsEmptyChainAndMalformedPin() {
        assertThrows(CertificateException::class.java) {
            PinnedTrustManager("0".repeat(64)).checkServerTrusted(emptyArray(), "ECDSA")
        }
        assertThrows(IllegalArgumentException::class.java) { PinnedTrustManager("trusted") }
    }
}
