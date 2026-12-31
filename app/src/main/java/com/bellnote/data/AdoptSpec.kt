package com.bellnote.data

/**
 * 「纳入 Bellnote 管理」：把日历里已有的一条事件转成账本用的 TodoSpec。
 *
 * 纳入只是把它登记给 Bellnote 管，不改日历内容；但账本里必须保存原事件的字段
 * （尤其是重复规则），否则之后对账会误报「不一致」，点修复还会把原事件的重复规则清掉。
 */
object AdoptSpec {

    fun from(
        title: String,
        startMillis: Long,
        endMillis: Long,
        note: String?,
        repeat: RepeatRule,
        allDay: Boolean = false
    ): TodoSpec {
        val minutes = ((endMillis - startMillis) / 60_000L).toInt().coerceAtLeast(1)
        return TodoSpec(
            title = title,
            startMillis = if (allDay) AllDayDates.utcStart(startMillis) else startMillis,
            durationMinutes = if (allDay) AllDayDates.wholeDayMinutes(minutes) else minutes,
            note = note,
            repeat = repeat,
            allDay = allDay
        )
    }
}
