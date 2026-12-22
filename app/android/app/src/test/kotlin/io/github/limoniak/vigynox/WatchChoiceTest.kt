package io.github.limoniak.vigynox

import org.junit.Assert.assertEquals
import org.junit.Test

class WatchChoiceTest {
    @Test
    fun onlyTheChosenAlertsReachTheWatch() {
        fun reach(choice: String?) = listOf("urgent", "normal", "silent").filter { Notifier.onWatch(choice, it) }
        assertEquals(listOf("urgent", "normal", "silent"), reach(null))
        assertEquals(listOf("urgent"), reach("urgent"))
        assertEquals(emptyList<String>(), reach("none"))
    }
}
