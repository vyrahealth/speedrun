package com.speedrun.agent

/**
 * Fork: how a drag that must not fling ends, apart from the phone so that it can be tested.
 *
 * It ends with a CANCEL (scroll views fling only on a lift), but a list pulled past its end takes
 * the next touch as its own after a CANCEL, however late, and a tap does nothing. So a drag lifts
 * when it brought its list to an end, or pulled at the end it heads to: there is nowhere left to
 * fling to.
 */
internal object Drag {
    const val LIFT = 1
    const val CANCEL = 2
    const val CANCEL_NO_LIST = 3 // nothing there scrolls: a short drag's lift would press what is under the finger
    const val CANCEL_AGAIN = 4 // and then a short drag that lifts (end)

    /** A view that scrolls up and down. Where it can still go: 1 back (up), 2 forward (down), 3 both, 0 nowhere. */
    interface List {
        /** As the last read of the screen saw it. */
        val ends: Int

        /** As it is now, 0 when it is gone. */
        fun now(): Int
    }

    /**
     * The list a drag pulls, of those under the finger, outermost first: the innermost that could move
     * when the screen was read, else the innermost. That one may have filled since: a chat with room
     * to spare whose answer came in just before the drag. So it is asked again (before, in end).
     */
    fun <T : List> under(finger: Collection<T>): T? = finger.lastOrNull { it.ends != 0 } ?: finger.lastOrNull()

    /**
     * before, after: the list's ends right before the drag and at its end, 0 with no list. up: the
     * finger went up, the list forward. A list that could not move when the finger came down never
     * takes that drag (ScrollView decides then), so one that fills later needs no lift: it would
     * press what is under the finger. But one that filled in the milliseconds around the finger
     * coming down may have taken it, and looks the same from here (1 tap of 24 lost). So where such a
     * list is at its end, a short drag follows, which it does take: lifted, it is at rest again, and
     * nothing under the finger is pressed.
     */
    fun end(before: Int, after: Int, up: Boolean): Int {
        val headed = if (up) 1 else 2 // what is left at the end the drag heads to
        return when {
            before == 0 -> if (after == headed) CANCEL_AGAIN else CANCEL_NO_LIST
            (after == 1 || after == 2) && (after == headed || after != before) -> LIFT
            else -> CANCEL
        }
    }
}
