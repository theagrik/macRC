package com.macrc.network

import android.annotation.SuppressLint
import java.security.MessageDigest
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import javax.net.ssl.X509TrustManager

// Exact out-of-band certificate pin is the trust anchor for the Mac's self-signed cert.
// System roots cannot validate it. No connection is accepted without a matching SHA-256 pin.
@SuppressLint("CustomX509TrustManager")
class PinnedTrustManager(private val pin: String) : X509TrustManager {
    init {
        require(pin.matches(Regex("[0-9a-f]{64}"))) { "Invalid certificate fingerprint" }
    }

    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()

    override fun checkClientTrusted(chain: Array<X509Certificate>, authType: String) {
        throw CertificateException("Client authentication unsupported")
    }

    override fun checkServerTrusted(chain: Array<X509Certificate>, authType: String) {
        if (chain.isEmpty()) throw CertificateException("Missing certificate")
        chain[0].checkValidity()
        val hash =
            MessageDigest.getInstance("SHA-256").digest(chain[0].encoded).joinToString("") {
                "%02x".format(it.toInt() and 255)
            }
        if (!MessageDigest.isEqual(hash.toByteArray(), pin.toByteArray()))
            throw CertificateException("Mac certificate fingerprint does not match")
    }
}
