package com.speedrun.agent

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class KeyboardSlideTest {
    private val slide = KeyboardSlide()

    /** How many looks a tap waits, given how far the keyboard hangs over at each. */
    private fun looks(vararg over: Int): Int {
        slide.start()
        return over.takeWhile { slide.moves(it) }.size
    }

    @Test fun `a keyboard at rest, or none, is not waited for`() {
        assertEquals(0, looks(0, 0))
    }

    @Test fun `one sliding out is, until it is gone`() {
        assertEquals(4, looks(120, 479, 900, 1400, 0))
    }

    @Test fun `a slide that stalls for a few looks is still one`() {
        assertEquals(6, looks(300, 300, 300, 300, 700, 1200, 0))
    }

    @Test fun `a keyboard that rests over the edge is waited for once`() {
        assertEquals(KeyboardSlide.LOOKS, looks(*IntArray(12) { 48 }))
        slide.start()
        assertFalse(slide.moves(48))
        assertTrue(slide.moves(200)) // and seen when it goes
    }

    @Test fun `a height is forgotten with its keyboard`() {
        looks(*IntArray(12) { 48 })
        assertEquals(0, looks(0))
        assertTrue(slide.moves(48))
    }
}
