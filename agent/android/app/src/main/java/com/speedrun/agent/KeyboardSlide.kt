package com.speedrun.agent

/**
 * Fork: whether the keyboard is on its way in or out, from how far its window hangs over the bottom
 * of the screen, look after look: it slides in from there and out to there, and lies inside when it
 * rests. No accessibility event tells of a slide, and what the keyboard pushed up moves with it. One
 * that hangs over at the same height for [LOOKS] looks rests there, and that height is remembered
 * until the keyboard has gone.
 */
internal class KeyboardSlide {
    private var last = 0
    private var same = 0
    private var restsAt = 0

    fun start() {
        last = 0
        same = 0
    }

    fun moves(over: Int): Boolean {
        if (over <= 0) restsAt = 0
        if (over <= 0 || over == restsAt) return false
        same = if (over == last) same + 1 else 0
        last = over
        if (same < LOOKS) return true
        restsAt = over
        return false
    }

    companion object {
        const val LOOKS = 8
    }
}
