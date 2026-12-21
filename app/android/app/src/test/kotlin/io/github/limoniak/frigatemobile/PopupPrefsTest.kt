package io.github.limoniak.frigatemobile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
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
    fun onlyChosenCamerasPop() {
        val p = PopupPrefs.parse("""{"cams":["1/entree"]}""")
        assertTrue(p.accepts(1, "entree"))
        assertFalse(p.accepts(2, "entree"))
        assertTrue(PopupPrefs().accepts(2, "jardin"))
        assertFalse(PopupPrefs.parse("""{"cams":[]}""").accepts(1, "entree"))
        assertFalse(PopupPrefs(on = false).accepts(1, "entree"))
    }
}
