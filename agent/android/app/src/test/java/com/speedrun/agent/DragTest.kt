package com.speedrun.agent

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Test

class DragTest {
    private class View(override var ends: Int) : Drag.List

    /** A drag up over these views, outermost first; `meanwhile` is what the app does during it. */
    private fun dragUp(vararg views: View, meanwhile: () -> Unit = {}): Int {
        val list = Drag.under(views.toList())
        val before = list?.ends ?: 0
        meanwhile()
        return Drag.end(before, list?.ends ?: 0, up = true)
    }

    @Test fun `a chat that filled during the drag is lifted`() {
        val chat = View(0)
        assertEquals(Drag.LIFT, dragUp(chat) { chat.ends = 1 })
    }

    @Test fun `a list brought to its end is lifted, and one pulled at it`() {
        val list = View(3)
        assertEquals(Drag.LIFT, dragUp(list) { list.ends = 1 })
        assertEquals(Drag.LIFT, dragUp(View(1)))
    }

    @Test fun `a list with more to come is cancelled, or it flings`() {
        assertEquals(Drag.CANCEL, dragUp(View(3)))
        val chat = View(0)
        assertEquals(Drag.CANCEL, dragUp(chat) { chat.ends = 3 })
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
