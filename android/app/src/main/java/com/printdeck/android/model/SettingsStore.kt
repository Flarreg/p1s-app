package com.printdeck.android.model

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import uniffi.p1s_ffi.PrinterSettings
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * The printer's details. The access code is encrypted with a key that stays
 * inside Android's keystore on this phone, so a copy of the app's files
 * doesn't give it away.
 */
class SettingsStore(context: Context) {
    private val p = context.getSharedPreferences("printer", Context.MODE_PRIVATE)

    fun load(): PrinterSettings? {
        val raw = p.getString(KEY, null) ?: return null
        return runCatching {
            val o = JSONObject(raw)
            PrinterSettings(
                name = o.optString("name"),
                host = o.getString("host"),
                serial = o.getString("serial"),
                accessCode = decrypt(o.getString("code")),
                certFingerprint = o.optString("cert").ifEmpty { null },
                mqttPort = o.optInt("mqtt", 0).takeIf { it > 0 }?.toUShort(),
                ftpsPort = o.optInt("ftps", 0).takeIf { it > 0 }?.toUShort(),
                cameraPort = o.optInt("camera", 0).takeIf { it > 0 }?.toUShort(),
            )
        }.getOrNull()
    }

    fun save(s: PrinterSettings) {
        val o = JSONObject()
            .put("name", s.name)
            .put("host", s.host)
            .put("serial", s.serial)
            .put("code", encrypt(s.accessCode))
            .put("cert", s.certFingerprint ?: "")
            .put("mqtt", s.mqttPort?.toInt() ?: 0)
            .put("ftps", s.ftpsPort?.toInt() ?: 0)
            .put("camera", s.cameraPort?.toInt() ?: 0)
        p.edit().putString(KEY, o.toString()).apply()
    }

    fun clear() = p.edit().remove(KEY).apply()

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build()
        )
        return gen.generateKey()
    }

    private fun encrypt(plain: String): String {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, key())
        val out = c.iv + c.doFinal(plain.toByteArray())
        return Base64.encodeToString(out, Base64.NO_WRAP)
    }

    private fun decrypt(sealed: String): String {
        val bytes = Base64.decode(sealed, Base64.NO_WRAP)
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, 12))
        return String(c.doFinal(bytes, 12, bytes.size - 12))
    }

    private companion object {
        const val KEY = "printer"
        const val ALIAS = "printdeck.accessCode"
    }
}
