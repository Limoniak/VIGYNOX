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
        if (file.exists()) {
            try {
                val blob = file.readBytes()
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(Cipher.DECRYPT_MODE, kek(), GCMParameterSpec(128, blob, 0, IV_LEN))
                return cipher.doFinal(blob, IV_LEN, blob.size - IV_LEN)
            } catch (e: Exception) {
                // Clé Keystore perdue ou invalidée : les anciens secrets sont illisibles,
                // les serveurs seront à ressaisir. On repart d'une nouvelle clé.
                file.delete()
            }
        }
        val dek = ByteArray(32).also { SecureRandom().nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, kek())
        val tmp = File(ctx.noBackupFilesDir, "$FILE.tmp")
        tmp.writeBytes(cipher.iv + cipher.doFinal(dek))
        tmp.renameTo(file)
        return dek
    }

    private fun kek(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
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
