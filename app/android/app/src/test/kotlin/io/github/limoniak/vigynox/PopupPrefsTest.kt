package io.github.limoniak.vigynox

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class PopupPrefsTest {
    @Test
    fun missingOrBrokenSettingsUseDefaults() {
        assertEquals(PopupPrefs(), PopupPrefs.parse(null))
        assertEquals(PopupPrefs(), PopupPrefs.parse("pas du json"))
        assertEquals(PopupPrefs(), PopupPrefs.parse("""{"pos":"nulle part"}"""))
    }

    @Test
    fun valuesStayInBounds() {
        val p = PopupPrefs.parse("""{"size":500,"secs":0,"opacity":1,"pos":"bc","media":"photo"}""")
        assertEquals(listOf(100, 3, 20), listOf(p.size, p.secs, p.opacity))
        assertEquals("bc", p.pos)
    }

    @Test
    fun urgentAlertsOverrideOnlyWhatTheyChange() {
        val json = """{"size":25,"pos":"bl","remote":true,"urgent":{"size":60,"sound":true}}"""
        assertEquals(PopupPrefs(size = 25, pos = "bl", remote = true), PopupPrefs.parse(json))
        assertEquals(PopupPrefs(size = 60, pos = "bl", remote = true, sound = true), PopupPrefs.parse(json, urgent = true))
        assertEquals(PopupPrefs(size = 25), PopupPrefs.parse("""{"size":25,"urgent":null}""", urgent = true))
    }

    @Test
    fun onlyChosenCamerasPop() {
        val p = PopupPrefs.parse("""{"cams":["1/entree"]}""")
        assertNull(p.blocked(1, "entree"))
        assertEquals("camera", p.blocked(2, "entree"))
        assertNull(PopupPrefs().blocked(2, "jardin"))
        assertNotNull(PopupPrefs.parse("""{"cams":[]}""").blocked(1, "entree"))
        assertEquals("off", PopupPrefs(on = false).blocked(1, "entree"))
    }

    @Test
    fun windowTakesTheShapeOfThePicture() {
        assertEquals(672 to 378, PopupPrefs.frame(16f / 9, 672, 1808, 968))
        // Reolink Duo : plus large et plus basse, même surface.
        val (w, h) = PopupPrefs.frame(8f / 3, 672, 1808, 968)
        assertEquals(8f / 3, w.toFloat() / h, 0.02f)
        assertEquals(672f * 378, w.toFloat() * h, 2000f)
        // Plein écran : jamais plus grand que la place disponible, sans déformer.
        assertEquals(1920 to 720, PopupPrefs.frame(8f / 3, 1920, 1920, 990))
        assertEquals(990 to 990, PopupPrefs.frame(1f, 1920, 1920, 990))
    }
}
