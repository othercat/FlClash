package com.follow.clash

/** Only actual internet tethering is remembered. Values are local flags, not platform type IDs. */
internal object RestorePlan {
    const val WIFI = 1
    const val USB = 2
    const val BOTH = WIFI or USB

    fun carry(savedBoot: Int, nowBoot: Int, saved: Int): Int =
        if (nowBoot > 0 && savedBoot == nowBoot - 1 && saved in WIFI..BOTH) saved else 0

    fun completed(wanted: Int, active: Int, sent: Int, guarded: Boolean): Boolean =
        guarded && wanted in WIFI..BOTH && active in WIFI..BOTH && sent in WIFI..BOTH &&
            sent and wanted == sent && active and wanted == wanted

    fun mayReturnHome(
        wanted: Int, active: Int, sent: Int, guarded: Boolean,
        unlocked: Boolean, original: Int, focused: Int, attempted: Boolean,
    ): Boolean = !attempted && unlocked && original >= 0 && original == focused &&
        completed(wanted, active, sent, guarded)

    fun next(wanted: Int, active: Int, sent: Int, allowed: Boolean): Int {
        if (!allowed || wanted !in WIFI..BOTH || active !in 0..BOTH || sent !in 0..BOTH) return 0
        // Wait for the system callback before opening the other interface. Never retry a click.
        if (sent and active != sent) return 0
        val remaining = wanted and (active or sent).inv()
        return when {
            remaining and WIFI != 0 -> WIFI
            remaining and USB != 0 -> USB
            else -> 0
        }
    }
}
