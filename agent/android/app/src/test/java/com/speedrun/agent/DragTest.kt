package com.speedrun.agent

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Test

class DragTest {
    /** ends: when the screen was read. fresh: since then. */
    private class View(override val ends: Int, var fresh: Int = ends) : Drag.List {
        override fun now() = fresh
    }

    /** A drag up over these views, outermost first; `meanwhile` is what the app does during it. */
    private fun dragUp(vararg views: View, meanwhile: () -> Unit = {}): Int {
        val list = Drag.under(views.toList())
        val before = list?.now() ?: 0
        meanwhile()
        return Drag.end(before, list?.now() ?: 0, up = true)
    }

    @Test fun `a chat that filled after the read, before the drag, is lifted at its end`() {
        assertEquals(Drag.LIFT, dragUp(View(0, fresh = 1)))
    }

    @Test fun `a list that fills during the drag never took it, so nothing is lifted`() {
        for (ends in 1..3) {
            val list = View(0)
            assertEquals(Drag.CANCEL_NO_LIST, dragUp(list) { list.fresh = ends })
        }
    }

    @Test fun `a list brought to its end is lifted, and one pulled at it`() {
        val list = View(3)
        assertEquals(Drag.LIFT, dragUp(list) { list.fresh = 1 })
        assertEquals(Drag.LIFT, dragUp(View(1)))
    }

    @Test fun `a list with more to come is cancelled, or it flings`() {
        assertEquals(Drag.CANCEL, dragUp(View(3)))
        assertEquals(Drag.CANCEL, dragUp(View(0, fresh = 3)))
    }

    @Test fun `a list at its other end that the drag did not move is cancelled`() {
        assertEquals(Drag.CANCEL, dragUp(View(2)))
    }

    @Test fun `where nothing scrolls the drag is cancelled`() {
        assertEquals(Drag.CANCEL_NO_LIST, dragUp())
        assertEquals(Drag.CANCEL_NO_LIST, dragUp(View(0)))
    }

    @Test fun `the innermost list that can move is the one`() {
        val page = View(3)
        val inner = View(1)
        assertSame(inner, Drag.under(listOf(page, inner)))
        assertSame(page, Drag.under(listOf(page, View(0))))
        assertNull(Drag.under(emptyList<View>()))
    }
}
