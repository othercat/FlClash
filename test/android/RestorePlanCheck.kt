package com.follow.clash

// Pure JVM checks for the decisions that precede a Settings or Quick Settings action.
// See android/9RT.md for the standalone command. No Android device is required.
private fun checkSelection() {
    for (wanted in 0..3) {
        for (savedBoot in listOf(-1, 7, 8, 9, 10)) {
            val expected = if (savedBoot == 8) wanted else 0
            check(RestorePlan.carry(savedBoot, 9, wanted) == expected)
        }
        for (active in 0..3) for (sent in 0..3) for (allowed in listOf(false, true)) {
            val expected = when {
                !allowed || sent and active != sent -> 0
                wanted and 1 != 0 && active and 1 == 0 -> RestorePlan.WIFI
                wanted and 2 != 0 && active and 2 == 0 -> RestorePlan.USB
                else -> 0
            }
            check(RestorePlan.next(wanted, active, sent, allowed) == expected) {
                "Selection failed for wanted=$wanted active=$active sent=$sent allowed=$allowed"
            }
        }
    }
    check(RestorePlan.carry(0, 0, 3) == 0)
    check(RestorePlan.carry(1, 2, 4) == 0)
    check(RestorePlan.next(3, 0, 0, true) == RestorePlan.WIFI)
    check(RestorePlan.next(3, 1, 1, true) == RestorePlan.USB)
}

private fun checkCompletionAndFocus() {
    val windows = listOf(-2, -1, 0, 57, 59)
    for (wanted in -1..4) for (active in -1..4) for (sent in -1..4) {
        // Spell out the allowed combinations independently of the production bit masks.
        val complete = when (wanted) {
            1 -> active in listOf(1, 3) && sent == 1
            2 -> active in listOf(2, 3) && sent == 2
            3 -> active == 3 && sent in 1..3
            else -> false
        }
        for (guarded in listOf(false, true)) {
            check(RestorePlan.completed(wanted, active, sent, guarded) == (guarded && complete))
        }
        for (original in listOf(-1, 0, 57)) for (focused in windows) {
            for (flags in 0..7) {
                val actual = RestorePlan.mayReturnHome(
                    wanted, active, sent,
                    guarded = flags and 1 != 0,
                    unlocked = flags and 2 != 0,
                    original = original,
                    focused = focused,
                    attempted = flags and 4 != 0,
                )
                val expected = complete && flags == 3 && original >= 0 && original == focused
                check(actual == expected) {
                    "Home failed for wanted=$wanted active=$active sent=$sent " +
                        "original=$original focused=$focused flags=$flags"
                }
            }
        }
    }
}

fun main() {
    checkSelection()
    checkCompletionAndFocus()
}
