package io.github.limoniak.vigynox

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class PollChoiceTest {
    @Test
    fun onlyAsleepOnBatteryAndChosen() {
        assertEquals(5, PollReceiver.minutes("5", interactive = false, plugged = false) { false })
        assertEquals(0, PollReceiver.minutes("5", interactive = true, plugged = false) { false })
        assertEquals(0, PollReceiver.minutes("5", interactive = false, plugged = true) { false })
        assertEquals(0, PollReceiver.minutes(null, interactive = false, plugged = false) { false })
        assertEquals(0, PollReceiver.minutes("x", interactive = false, plugged = false) { false })
    }

    @Test
    fun googleKeepsTheConnectionUntilItHasProvenItself() {
        assertEquals(0, PollReceiver.minutes("google", interactive = false, plugged = false) { false })
        assertEquals(15, PollReceiver.minutes("google", interactive = false, plugged = false) { true })
        assertEquals(0, PollReceiver.minutes("google", interactive = true, plugged = false) { true })
        assertEquals(0, PollReceiver.minutes("google", interactive = false, plugged = true) { true })
    }

    @Test
    fun googleAnswersAreReadStrictly() {
        assertEquals(12L to "abc:APA91b_x", PushReceiver.registration("0:12:abc:APA91b_x"))
        for (bad in listOf(null, "", "abc", "0:12", "0:12:", "0:x:jeton")) assertNull(PushReceiver.registration(bad))
        assertEquals(3L to "BKey-_1", PushReceiver.wakeup("wp:3:BKey-_1"))
        for (bad in listOf(null, "", "wp:3", "xx:3:cle", "wp:x:cle")) assertNull(PushReceiver.wakeup(bad))
    }
}
