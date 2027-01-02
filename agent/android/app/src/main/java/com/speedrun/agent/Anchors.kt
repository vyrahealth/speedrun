package com.speedrun.agent

import kotlin.math.abs

/**
 * Fork: where an element counts as being while a settle looks for a screen at rest: where it was
 * first seen, for as long as it stays within [slack] px of that on every side. A decoration that
 * sways by a few pixels (a wave in a glass, slow and with pauses) held a screen off for up to 10 s:
 * too slow to be seen as an animation that never ends, and never quite still. Whatever goes
 * somewhere, a list or a sheet, leaves its place at once and counts as moving, however slowly.
 */
internal class Anchors(private val slack: Int) {
    private val at = HashMap<Long, IntArray>()

    fun reset() = at.clear()

    /** The frame element `id` counts as having, given the one it has. */
    fun of(id: Long, left: Int, top: Int, right: Int, bottom: Int): IntArray {
        val a = at[id]
        if (a != null && abs(a[0] - left) <= slack && abs(a[1] - top) <= slack && abs(a[2] - right) <= slack && abs(a[3] - bottom) <= slack) return a
        return intArrayOf(left, top, right, bottom).also { at[id] = it }
    }
}
