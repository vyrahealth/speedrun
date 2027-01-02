package com.speedrun.agent

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AnchorsTest {
    /** Whether an element whose top goes through these values counts as still at every look. */
    private fun still(vararg tops: Int): Boolean {
        val anchors = Anchors(slack = 3)
        return tops.map { anchors.of(1, 81, it, 166, it + 20).toList() }.distinct().size == 1
    }

    @Test fun `a wave that sways by a few pixels is still`() {
        assertTrue(still(1464, 1463, 1466, 1464, 1463, 1466))
    }

    @Test fun `a list that creeps on is not, however slowly`() {
        assertFalse(still(1464, 1465, 1466, 1467, 1468))
        assertFalse(still(1464, 1444))
    }

    @Test fun `an element that grows on one side is not`() {
        val anchors = Anchors(slack = 3)
        anchors.of(1, 0, 0, 100, 100)
        assertTrue(anchors.of(1, 0, 0, 100, 140)[3] == 140)
    }

    @Test fun `each element has its own place, and a reset forgets them`() {
        val anchors = Anchors(slack = 3)
        anchors.of(1, 0, 0, 10, 10)
        assertTrue(anchors.of(2, 1, 1, 11, 11)[0] == 1)
        anchors.reset()
        assertTrue(anchors.of(1, 2, 2, 12, 12)[0] == 2)
    }
}
