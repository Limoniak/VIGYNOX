package io.github.limoniak.vigynox

import org.junit.Assert.assertEquals
import org.junit.Test

class PollChoiceTest {
    @Test
    fun onlyAsleepOnBatteryAndChosen() {
        assertEquals(5, PollReceiver.minutes("5", interactive = false, plugged = false))
        assertEquals(0, PollReceiver.minutes("5", interactive = true, plugged = false))
        assertEquals(0, PollReceiver.minutes("5", interactive = false, plugged = true))
        assertEquals(0, PollReceiver.minutes(null, interactive = false, plugged = false))
        assertEquals(0, PollReceiver.minutes("x", interactive = false, plugged = false))
    }
}
