package io.github.limoniak.frigatemobile

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import java.io.File
import java.security.KeyStore
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Clé de 32 octets qui chiffre les secrets des serveurs dans le core Rust.
 * Elle est elle-même chiffrée par une clé du Keystore Android, non exportable
 * (StrongBox si le téléphone en a une), et stockée hors des sauvegardes.
 */
object KeyVault {
    private const val ALIAS = "frigate_mobile_kek"
    private const val FILE = "data_key.bin"
    private const val IV_LEN = 12

    @Synchronized
    fun dataKey(ctx: Context): ByteArray {
        val file = File(ctx.noBackupFilesDir, FILE)
        if (file.exists()) decrypt(file.readBytes())?.let { return it }
        val dek = ByteArray(32).also { SecureRandom().nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, kek())
        val tmp = File(ctx.noBackupFilesDir, "$FILE.tmp")
        tmp.writeBytes(cipher.iv + cipher.doFinal(dek))
        if (!tmp.renameTo(file)) throw java.io.IOException("clé non enregistrée")
        return dek
    }

    /**
     * Rend la clé, ou null si elle est définitivement perdue (les serveurs seront à ressaisir). Une panne passagère
     * du Keystore (fréquente juste après le démarrage) lève une exception : l'effacer perdrait tous les serveurs.
     */
    private fun decrypt(blob: ByteArray): ByteArray? {
        for (attempt in 1..4) {
            try {
                val key = existingKek() ?: return null
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, blob, 0, IV_LEN))
                return cipher.doFinal(blob, IV_LEN, blob.size - IV_LEN)
            } catch (e: javax.crypto.AEADBadTagException) {
                return null
            } catch (e: android.security.keystore.KeyPermanentlyInvalidatedException) {
                return null
            } catch (e: IllegalArgumentException) {
                return null // fichier tronqué
            } catch (e: Exception) {
                if (attempt == 4) throw e
                Thread.sleep(200L * attempt)
            }
        }
        error("inatteignable")
    }

    private fun existingKek(): SecretKey? =
        KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.getKey(ALIAS, null) as? SecretKey

    private fun kek(): SecretKey {
        existingKek()?.let { return it }
        return try {
            generate(strongBox = true)
        } catch (e: StrongBoxUnavailableException) {
            generate(strongBox = false)
        }
    }

    private fun generate(strongBox: Boolean): SecretKey {
        val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setIsStrongBoxBacked(strongBox)
            .build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            .apply { init(spec) }
            .generateKey()
    }
}
