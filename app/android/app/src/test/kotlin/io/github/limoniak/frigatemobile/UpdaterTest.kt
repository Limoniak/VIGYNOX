package io.github.limoniak.frigatemobile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class UpdaterTest {
    @Test
    fun onlyNewerVersionsAreInstalled() {
        assertTrue(Updater.isNewer("v0.1.12", "0.1.9")) // nombres, pas ordre alphabétique
        assertTrue(Updater.isNewer("v0.2", "0.1.99"))
        assertFalse(Updater.isNewer("v0.1.9", "0.1.9"))
        assertFalse(Updater.isNewer("v0.1.8", "0.1.9"))
        assertFalse(Updater.isNewer("nightly", "0.1.9"))
        assertFalse(Updater.isNewer("v0.1.9", ""))
    }

    @Test
    fun apkMatchesTheDevice() {
        val names = listOf("vigynox-v0.1.4-arm64-v8a.apk", "vigynox-v0.1.4-arm64-v8a.apk.sha256", "vigynox-v0.1.4-armeabi-v7a.apk")
        assertEquals(names[0], Updater.pickApk(names, listOf("arm64-v8a", "armeabi-v7a")))
        assertEquals(names[2], Updater.pickApk(names, listOf("armeabi-v7a")))
        assertNull(Updater.pickApk(names, listOf("x86_64")))
    }
}
