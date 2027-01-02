package com.speedrun.agent

/**
 * Fork: where an element counts as being while a settle looks for a screen at rest: the range its
 * frame has covered, for as long as that stays within [slack] px on every side. An element that
 * moves inside it has not gone anywhere. One that leaves it has, by a single pixel even: a list
 * that creeps on does at every look, and counts as moving.
 *
 * A decoration that sways by a few pixels (a wave in a glass, slow and with pauses) held a screen
 * off for up to 10 s: too slow to be seen as an animation that never ends, and never quite still.
 * Its range takes a few looks to learn, so that of an element seen to turn around [KNOWN_TURNS]
 * times is kept for the next settles ([settle]), until the element leaves it.
 */
internal class Sways(private val slack: Int) {
    private class Seen(val low: IntArray, val high: IntArray, var last: IntArray) {
        val way = IntArray(4) // which way each side moved last: -1, 1, or 0 for not yet
        var turns = 0
    }

    private val seen = HashMap<Long, Seen>()

    /** A new settle, or another window: only the elements known to sway are remembered. */
    fun settle() {
        seen.values.removeIf { it.turns < KNOWN_TURNS }
        if (seen.size > KEPT_MAX) seen.clear()
    }

    /** The place of element `id`, now at this frame: another one than at the last look if it moved. */
    fun of(id: Long, left: Int, top: Int, right: Int, bottom: Int): Long {
        val now = intArrayOf(left, top, right, bottom)
        var s = seen[id]
        if (s == null || (0..3).any { maxOf(s!!.high[it], now[it]) - minOf(s!!.low[it], now[it]) > slack }) {
            s = Seen(now.clone(), now.clone(), now)
            seen[id] = s
        } else {
            var turned = false
            for (side in 0..3) {
                val way = Integer.signum(now[side] - s.last[side])
                if (way == 0) continue
                if (s.way[side] == -way) turned = true
                s.way[side] = way
                s.low[side] = minOf(s.low[side], now[side])
                s.high[side] = maxOf(s.high[side], now[side])
            }
            if (turned) s.turns++
            s.last = now
        }
        var place = 0L
        for (side in 0..3) place = (place * 31 + s.low[side]) * 31 + s.high[side]
        return place
    }

    companion object {
        const val KNOWN_TURNS = 3
        const val KEPT_MAX = 500
    }
}
