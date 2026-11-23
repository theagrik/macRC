package com.macrc.network

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import org.json.JSONObject

class Config(private val context: Context) {
    private val prefs = context.getSharedPreferences("macrc", Context.MODE_PRIVATE)
    var data: JSONObject = JSONObject(prefs.getString("connection", "{}") ?: "{}")
        private set

    val primary
        get() = data.optString("primary")

    val reserve
        get() = data.optString("reserve")

    val port
        get() = data.optInt("port", 8443)

    val fingerprint
        get() = data.optString("fingerprint").lowercase().replace(":", "").replace(" ", "").trim()

    val identifier: String
        get() {
            if (!data.has("identifier")) {
                data.put("identifier", UUID.randomUUID().toString())
                save()
            }
            return data.getString("identifier")
        }

    val network
        get() = data.optJSONObject("network")

    val addresses: List<String>
        get() {
            val list = mutableListOf(primary, reserve)
            val interfaces = network?.optJSONArray("interfaces")
            if (interfaces != null)
                for (i in 0 until interfaces.length()) list.add(
                    interfaces.getJSONObject(i).optString("ip")
                )
            return list.filter { it.isNotBlank() }.distinct()
        }

    fun update(primary: String, reserve: String, port: Int, fingerprint: String) {
        data
            .put("primary", primary.trim())
            .put("reserve", reserve.trim())
            .put("port", port)
            .put("fingerprint", fingerprint)
        save()
    }

    fun syncNetwork(n: JSONObject) {
        data.put("network", n)
        save()
    }

    private fun save() {
        prefs.edit().putString("connection", data.toString()).apply()
    }

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey("macrc-token", null) as? SecretKey)?.let {
            return it
        }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            .apply {
                init(
                    KeyGenParameterSpec.Builder(
                            "macrc-token",
                            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                        )
                        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                        .build()
                )
            }
            .generateKey()
    }

    fun token(): String =
        try {
            val encoded = prefs.getString("token", null) ?: return ""
            val b = Base64.decode(encoded, Base64.NO_WRAP)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, b.copyOfRange(0, 12)))
            String(cipher.doFinal(b.copyOfRange(12, b.size)), Charsets.UTF_8)
        } catch (_: Exception) {
            ""
        }

    private fun encryptedToken(token: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        return Base64.encodeToString(cipher.iv + cipher.doFinal(token.toByteArray()), Base64.NO_WRAP)
    }

    fun saveToken(token: String) {
        prefs.edit().putString("token", encryptedToken(token)).apply()
    }

    internal fun completePairing(
        primary: String, reserve: String, port: Int, identifier: String, result: PairingHandshake.Result
    ) {
        val settings = JSONObject().put("primary", primary.trim()).put("reserve", reserve.trim())
            .put("port", port).put("identifier", identifier).put("fingerprint", result.fingerprint)
            .put("network", result.network)
        prefs.edit().putString("connection", settings.toString())
            .putString("token", encryptedToken(result.token)).apply()
        data = settings
    }

    fun forget() {
        prefs.edit().remove("token").apply()
    }
}
