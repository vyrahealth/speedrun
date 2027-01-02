package com.speedrun.agent

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SwaysTest {
    private val sways = Sways(slack = 4)
    private fun look(top: Int, id: Long = 1) = sways.of(id, 81, top, 166, top + 20)

    /** A settle takes a screen for still at three looks in a row that agree. */
    private fun rests(vararg tops: Int) = tops.map { look(it) }.windowed(3).any { it.distinct().size == 1 }

    @Test fun `a wave is still once it has been up and down`() {
        // As read on a phone, a look every 0.8 s.
        assertTrue(rests(1464, 1463, 1464, 1463, 1466, 1466, 1464))
        assertEquals(look(1463), look(1466))
    }

    @Test fun `a list that creeps on never is, however slowly`() {
        assertFalse(rests(1464, 1465, 1466, 1467, 1468, 1469, 1470, 1471))
        assertFalse(rests(1464, 1464, 1465, 1465, 1466, 1466, 1467, 1467))
    }

    @Test fun `one that slides out to its end is not before it is there`() {
        assertFalse(rests(1500, 1480, 1470, 1466, 1464, 1463))
        assertTrue(rests(1463, 1463, 1463))
    }

    @Test fun `an element that grows on one side is not still`() {
        assertNotEquals(sways.of(1, 0, 0, 100, 100), sways.of(1, 0, 0, 100, 102))
        assertNotEquals(sways.of(1, 0, 0, 100, 102), sways.of(1, 0, 0, 100, 140))
    }

    @Test fun `a wave known from one settle is still from the first look of the next`() {
        for (top in intArrayOf(1464, 1463, 1464, 1463, 1466)) look(top)
        sways.settle()
        assertTrue(rests(1466, 1464, 1463))
    }

    @Test fun `what only came to its place is not remembered`() {
        for (top in intArrayOf(1464, 1467, 1465)) look(top) // a sheet that overshot, once
        sways.settle()
        assertFalse(rests(1465, 1466, 1467))
    }

    @Test fun `a known wave that is scrolled away is forgotten`() {
        for (top in intArrayOf(1464, 1463, 1464, 1463, 1466)) look(top)
        look(1300)
        sways.settle()
        assertFalse(rests(1464, 1463, 1466))
    }

    @Test fun `each element has its own place`() {
        look(1464, id = 1)
        assertNotEquals(look(1464, id = 1), look(1466, id = 2))
    }
}
