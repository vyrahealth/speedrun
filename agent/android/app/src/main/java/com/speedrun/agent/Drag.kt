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

    /** A view that scrolls up and down. ends: where it can still go: 1 back (up), 2 forward (down), 3 both, 0 nowhere. */
    interface List {
        val ends: Int
    }

    /**
     * The list a drag pulls, of those under the finger, outermost first: the innermost that can move,
     * else the innermost. One that cannot move yet counts: a chat with room to spare filled while the
     * drag was under way, when its answer came in, and was at its end by the lift.
     */
    fun <T : List> under(finger: Collection<T>): T? = finger.lastOrNull { it.ends != 0 } ?: finger.lastOrNull()

    /** before, after: the list's ends around the drag, 0 with no list. up: the finger went up, the list forward. */
    fun end(before: Int, after: Int, up: Boolean): Int {
        val headed = if (up) 1 else 2 // what is left at the end the drag heads to
        return when {
            (after == 1 || after == 2) && (after == headed || after != before) -> LIFT
            before != 0 || after != 0 -> CANCEL
            else -> CANCEL_NO_LIST
        }
    }
}
