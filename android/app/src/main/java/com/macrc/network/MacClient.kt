package com.macrc.network

import android.content.Context
import com.macrc.system.QuotaNotifications
import java.io.IOException
import java.util.concurrent.TimeUnit
import javax.net.ssl.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import okhttp3.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject

class ApiError(message: String) : IOException(message)

class MacClient private constructor(context: Context) {
    val config = Config(context.applicationContext)
    val state = MutableStateFlow<JSONObject?>(null)
    val online = MutableStateFlow(false)
    val error = MutableStateFlow("")
    val paired = MutableStateFlow(config.token().isNotEmpty())
    val pairingCode = MutableStateFlow("")
    val pairingCodeConfirmed = MutableStateFlow(false)
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val notifications = QuotaNotifications(context.applicationContext)
    private var socket: WebSocket? = null
    private var connection: Job? = null
    private var generation = 0
    @Volatile private var activeHost = ""
    @Volatile private var stopped = true
    private var http: OkHttpClient? = null
    private val pendingPings =
        java.util.concurrent.ConcurrentHashMap<String, CompletableDeferred<Unit>>()
    private val throttles = mutableMapOf<String, Long>()

    private fun client(): OkHttpClient {
        http?.let {
            return it
        }
        val pin = config.fingerprint
        require(pin.matches(Regex("[0-9a-f]{64}"))) {
            "Enter all 64 certificate fingerprint characters from your Mac"
        }
        val trust = PinnedTrustManager(pin)
        val ssl = SSLContext.getInstance("TLS").apply { init(null, arrayOf(trust), null) }
        return OkHttpClient.Builder()
            .sslSocketFactory(ssl.socketFactory, trust)
            .hostnameVerifier { _, _ -> true }
            .followRedirects(false)
            .connectTimeout(1500, TimeUnit.MILLISECONDS)
            .readTimeout(1500, TimeUnit.MILLISECONDS)
            .writeTimeout(1500, TimeUnit.MILLISECONDS)
            .callTimeout(1500, TimeUnit.MILLISECONDS)
            .pingInterval(15, TimeUnit.SECONDS)
            .build()
            .also { http = it }
    }

    suspend fun request(
        path: String,
        method: String = "GET",
        body: JSONObject? = null,
        auth: Boolean = true,
    ): Pair<String, Int> =
        withContext(Dispatchers.IO) {
            val requestID = java.util.UUID.randomUUID().toString()
            val hosts =
                (listOf(activeHost) + config.addresses).filter { it.isNotEmpty() }.distinct()
            var last: Exception = ApiError("Enter your Mac's primary address")
            for (host in hosts) {
                try {
                    val url =
                        HttpUrl.Builder()
                            .scheme("https")
                            .host(host)
                            .port(config.port)
                            .addPathSegments("api/v1/$path")
                            .build()
                    val builder = Request.Builder().url(url)
                    if (auth) builder.header("Authorization", "Bearer ${config.token()}")
                    if (method != "GET")
                        builder
                            .header("X-Request-ID", requestID)
                            .method(
                                method,
                                (body ?: JSONObject())
                                    .toString()
                                    .toRequestBody("application/json".toMediaType()),
                            )
                    // Unlock verifies login after waking/focusing the lock screen.
                    // Keep connection failover fast but allow its bounded result wait.
                    val transport = if (path == "command" && body?.optString("type") == "power" && body.optString("action") == "unlock")
                        client().newBuilder().readTimeout(6, TimeUnit.SECONDS).callTimeout(8, TimeUnit.SECONDS).build()
                    else client()
                    transport.newCall(builder.build()).execute().use { response ->
                        val text = response.body?.string() ?: ""
                        if (!response.isSuccessful) {
                            if (response.code == 401) paired.value = false
                            throw ApiError(
                                runCatching { JSONObject(text).optString("error") }
                                    .getOrDefault("HTTP ${response.code}")
                            )
                        }
                        activeHost = host
                        return@withContext text to response.code
                    }
                } catch (e: ApiError) {
                    throw e
                } catch (e: Exception) {
                    last = e
                }
            }
            throw last
        }

    fun save(primary: String, reserve: String, port: Int, pin: String) {
        stop()
        config.update(primary, reserve, port, pin)
        http?.dispatcher?.cancelAll()
        http?.connectionPool?.evictAll()
        http = null
        activeHost = ""
    }

    suspend fun pair(name: String, primary: String, reserve: String, port: Int) {
        pairingCode.value = ""
        pairingCodeConfirmed.value = false
        error.value = ""
        try {
            val id = java.util.UUID.randomUUID().toString()
            val result = PairingHandshake(primary.trim(), reserve.trim(), port)
                .finish(name, id, { pairingCode.value = it }, { pairingCodeConfirmed.value })
            currentCoroutineContext().ensureActive()
            stop()
            config.completePairing(primary, reserve, port, id, result)
            http?.dispatcher?.cancelAll()
            http?.connectionPool?.evictAll()
            http = null
            activeHost = ""
            paired.value = true
            connect()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error.value = e.message ?: "Pairing failed"
        } finally {
            pairingCode.value = ""
            pairingCodeConfirmed.value = false
        }
    }

    @Synchronized
    fun connect() {
        if (config.token().isEmpty()) return
        stopped = false
        if (connection?.isActive == true) return
        val gen = ++generation
        connection =
            scope.launch {
                var rotate = false
                while (isActive && !stopped && gen == generation) {
                    try {
                        if (rotate)
                            activeHost =
                                config.addresses.firstOrNull { it != activeHost } ?: config.primary
                        else activeHost = config.primary
                        val (text, _) = request("state")
                        accept(JSONObject(text))
                        val completion = CompletableDeferred<Unit>()
                        val wsUrl =
                            HttpUrl.Builder()
                                .scheme("https")
                                .host(activeHost)
                                .port(config.port)
                                .addPathSegments("api/v1/ws")
                                .build()
                        val req =
                            Request.Builder()
                                .url(wsUrl)
                                .header("Authorization", "Bearer ${config.token()}")
                                .build()
                        val wsClient =
                            client()
                                .newBuilder()
                                .callTimeout(0, TimeUnit.MILLISECONDS)
                                .readTimeout(0, TimeUnit.MILLISECONDS)
                                .build()
                        socket =
                            wsClient.newWebSocket(
                                req,
                                object : WebSocketListener() {
                                    override fun onOpen(webSocket: WebSocket, response: Response) {
                                        if (gen == generation) {
                                            online.value = true
                                            error.value = ""
                                        }
                                    }

                                    override fun onMessage(webSocket: WebSocket, text: String) {
                                        if (gen != generation) return
                                        try {
                                            val event = JSONObject(text)
                                            when (event.optString("type")) {
                                                "pong" ->
                                                    pendingPings
                                                        .remove(event.optString("id"))
                                                        ?.complete(Unit)
                                                "state" -> accept(event.getJSONObject("data"))
                                                "quotas" -> {
                                                    val current =
                                                        state.value?.let {
                                                            JSONObject(it.toString())
                                                        } ?: JSONObject()
                                                    current.put(
                                                        "quotas",
                                                        event.getJSONArray("data"),
                                                    )
                                                    state.value = current
                                                    notifications.schedule(
                                                        event.getJSONArray("data")
                                                    )
                                                }
                                                "error" -> error.value = event.optString("error")
                                            }
                                        } catch (e: Exception) {
                                            error.value = e.message ?: "Invalid server frame"
                                        }
                                    }

                                    override fun onFailure(
                                        webSocket: WebSocket,
                                        t: Throwable,
                                        response: Response?,
                                    ) {
                                        completion.completeExceptionally(t)
                                    }

                                    override fun onClosed(
                                        webSocket: WebSocket,
                                        code: Int,
                                        reason: String,
                                    ) {
                                        completion.complete(Unit)
                                    }
                                },
                            )
                        val monitor = launch {
                            while (isActive) {
                                delay(15_000)
                                val id = java.util.UUID.randomUUID().toString()
                                val pong = CompletableDeferred<Unit>()
                                pendingPings[id] = pong
                                try {
                                    socket?.send(
                                        JSONObject().put("type", "ping").put("id", id).toString()
                                    )
                                    withTimeout(1500) { pong.await() }
                                } catch (e: Exception) {
                                    socket?.cancel()
                                    completion.completeExceptionally(e)
                                    return@launch
                                } finally {
                                    pendingPings.remove(id)
                                }
                            }
                        }
                        try {
                            completion.await()
                        } finally {
                            monitor.cancel()
                            socket?.cancel()
                        }
                    } catch (e: Exception) {
                        if (e is CancellationException) throw e
                        if (gen == generation) {
                            online.value = false
                            error.value = e.message ?: "Sleeping / Unreachable"
                        }
                    }
                    rotate = true
                    delay(2000)
                }
            }
    }

    private fun accept(data: JSONObject) {
        state.value = data
        online.value = true
        data.optJSONObject("system")?.optJSONObject("network")?.let(config::syncNetwork)
        data.optJSONArray("quotas")?.let(notifications::schedule)
    }

    @Synchronized
    fun stop() {
        stopped = true
        generation++
        connection?.cancel()
        connection = null
        socket?.cancel()
        socket = null
        online.value = false
    }

    fun command(body: JSONObject, throttle: Boolean = false) {
        val type = body.optString("type")
        if (throttle) {
            val now = System.nanoTime()
            val interval = if (type == "move" || type == "scroll") 16_000_000 else 100_000_000
            synchronized(throttles) {
                if (now - (throttles[type] ?: 0) < interval) return
                throttles[type] = now
            }
        }
        val ws = socket
        if (online.value && ws != null && ws.send(body.toString())) return
        action("command", body)
    }

    fun command(type: String, vararg values: Pair<String, Any>) {
        val b = JSONObject().put("type", type)
        values.forEach { b.put(it.first, it.second) }
        command(b)
    }

    suspend fun startWindow(provider: String) {
        val before = java.time.Instant.now().minusSeconds(2)
        request("quotas/$provider/start", "POST")
        repeat(60) {
            delay(1000)
            val quotas = JSONArray(request("quotas").first)
            for (i in 0 until quotas.length()) {
                val q = quotas.getJSONObject(i)
                if (q.optString("provider") != provider) continue
                if (q.optString("trigger_error").isNotEmpty())
                    throw ApiError(q.getString("trigger_error"))
                val started =
                    runCatching { java.time.Instant.parse(q.optString("started_at")) }.getOrNull()
                if (started != null && started >= before && !q.optBoolean("triggering")) {
                    notifications.schedule(quotas)
                    return
                }
            }
        }
        throw ApiError("Trigger still pending; open the dashboard to refresh its result")
    }

    fun action(path: String, body: JSONObject? = null) {
        scope.launch {
            try {
                if (path.startsWith("quotas/") && path.endsWith("/start"))
                    startWindow(path.removePrefix("quotas/").removeSuffix("/start"))
                else request(path, "POST", body)
            } catch (e: Exception) {
                error.value = e.message ?: "Request failed"
            }
        }
    }

    suspend fun wakeAndDisplay() {
        withContext(Dispatchers.IO) { WakeOnLAN.send(config) }
        val deadline = System.nanoTime() + 15_000_000_000L
        do {
            try {
                request("command", "POST", JSONObject().put("type", "power").put("action", "wake"))
                return
            } catch (e: CancellationException) {
                throw e
            } catch (e: ApiError) {
                throw e
            } catch (_: Exception) {}
            delay(750)
        } while (System.nanoTime() < deadline)
        throw ApiError("Wake packet sent; the Mac is still unreachable")
    }

    fun wake() {
        scope.launch {
            try {
                wakeAndDisplay()
                error.value = "Wake request sent"
                stop()
                connect()
            } catch (e: Exception) {
                error.value = e.message ?: "Wake failed"
                stop()
                connect()
            }
        }
    }

    fun forget() {
        stop()
        config.forget()
        paired.value = false
        state.value = null
    }

    companion object {
        @Volatile private var instance: MacClient? = null

        fun get(context: Context): MacClient =
            instance ?: synchronized(this) { instance ?: MacClient(context).also { instance = it } }
    }
}
