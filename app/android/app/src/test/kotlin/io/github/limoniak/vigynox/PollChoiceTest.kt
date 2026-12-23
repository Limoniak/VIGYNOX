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
        for (reply in listOf("0:12:abc:APA91b_x", "abc:APA91b_x")) assertEquals("abc:APA91b_x", PushReceiver.token(12, reply))
        for (bad in listOf(null, "", "0:12:")) assertNull(PushReceiver.token(12, bad))
        assertEquals(3L to "BKey-_1", PushReceiver.wakeup("wp:3:BKey-_1"))
        for (bad in listOf(null, "", "wp:3", "xx:3:cle", "wp:x:cle")) assertNull(PushReceiver.wakeup(bad))
    }
}
