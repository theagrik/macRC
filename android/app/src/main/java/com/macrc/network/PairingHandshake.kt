package com.macrc.network

import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.Locale
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.SSLContext
import javax.net.ssl.X509TrustManager
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject

internal class PairingHandshake(private val primary: String, private val reserve: String, private val port: Int) {
    data class Result(val token: String, val fingerprint: String, val network: JSONObject?)

    private fun url(host: String, route: String) =
        HttpUrl.Builder().scheme("https").host(host).port(port).addPathSegments(route).build()

    private fun transport(trust: X509TrustManager, timeout: Long): OkHttpClient {
        val ssl = SSLContext.getInstance("TLS").apply { init(null, arrayOf(trust), null) }
        return OkHttpClient.Builder()
            .sslSocketFactory(ssl.socketFactory, trust)
            .hostnameVerifier { _, _ -> true }
            .followRedirects(false)
            .retryOnConnectionFailure(false)
            .connectTimeout(1500, TimeUnit.MILLISECONDS)
            .callTimeout(timeout, TimeUnit.MILLISECONDS)
            .build()
    }

    private fun probe(host: String): String? {
        val fingerprint = AtomicReference<String>()
        val capture = object : X509TrustManager {
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                throw CertificateException("Unexpected client certificate")
            }
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                chain?.firstOrNull()?.let { fingerprint.set(digest(it.encoded).hex()) }
                // Leave the socket before sending HTTP. Only the pinned exchange can proceed.
                throw CertificateException("Pairing probe")
            }
        }
        val client = transport(capture, 1500)
        try {
            client.newCall(Request.Builder().url(url(host, "health")).build()).execute().close()
        } catch (_: java.io.IOException) {
            // A presented certificate is deliberately rejected during the probe.
        } finally {
            client.connectionPool.evictAll()
        }
        return fingerprint.get()
    }

    suspend fun finish(name: String, identifier: String, onCode: (String) -> Unit, confirmed: () -> Boolean): Result =
        withContext(Dispatchers.IO) {
            val (host, fingerprint) =
                sequenceOf(primary, reserve).filter { it.isNotBlank() }.distinct()
                    .firstNotNullOfOrNull { address ->
                        ensureActive()
                        probe(address)?.let { address to it }
                    } ?: throw ApiError("Could not reach macRC. Check the Mac address and network.")
            ensureActive()
            val client = transport(PinnedTrustManager(fingerprint), 4000)
            fun exchange(route: String, body: JSONObject? = null): Pair<JSONObject, Int> {
                ensureActive()
                val request = Request.Builder().url(url(host, "api/v1/$route"))
                if (body != null) request.post(body.toString().toRequestBody("application/json".toMediaType()))
                return client.newCall(request.build()).execute().use { response ->
                    ensureActive()
                    val data = JSONObject(response.body?.string() ?: "{}")
                    if (!response.isSuccessful)
                        throw ApiError(data.optString("error", "Mac pairing failed"))
                    data to response.code
                }
            }
            try {
                val nonce = ByteArray(32).also(SecureRandom()::nextBytes).hex()
                val (start, _) = exchange("pair", JSONObject()
                    .put("name", name).put("os", "android").put("identifier", identifier)
                    .put("commitment", digest(nonce.toByteArray()).hex()))
                val id = start.optString("id")
                if (start.optString("status") != "committed" || !id.matches(Regex("[0-9a-f]{64}")))
                    throw ApiError("Update macRC on your Mac to use automatic pairing")
                val bytes = digest("macrc-pair-v1:$fingerprint:$id:$nonce".toByteArray())
                val number = bytes.take(4).fold(0L) { acc, byte -> (acc shl 8) or (byte.toLong() and 255) }
                onCode(String.format(Locale.ROOT, "%06d", number % 1_000_000))
                exchange("pair/$id/verify", JSONObject().put("nonce", nonce))
                repeat(115) {
                    delay(1000)
                    if (!confirmed()) return@repeat
                    val (data, status) = exchange("pair/$id")
                    if (status == 200) {
                        val token = data.getString("token")
                        if (token.isEmpty()) throw ApiError("Pairing token missing")
                        return@withContext Result(token, fingerprint, data.optJSONObject("network"))
                    }
                }
                throw ApiError("Pairing expired")
            } finally {
                client.connectionPool.evictAll()
            }
        }

    private fun digest(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes)
    private fun ByteArray.hex() = joinToString("") { "%02x".format(Locale.ROOT, it.toInt() and 255) }
}
