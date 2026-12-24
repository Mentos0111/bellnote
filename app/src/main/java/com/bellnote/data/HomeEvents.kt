package com.bellnote.data

import com.bellnote.util.TimeFormat

/**
 * 首页「全部可写日历」的纯逻辑（不碰 Android，方便 JVM 单测）：
 * managed（own ∪ 已纳入，不受时间范围限制）∪ 范围内全部可写日历事件。
 */
object HomeEvents {

    /**
     * 并集：managed 优先，再并入范围内全部可写日历事件；按 id 去重，按 startMillis 升序。
     * 同 id 时保留 managed 那条（它带账本口径的 repeat / allDay，不允许被范围外的版本覆盖）。
     */
    fun merge(managed: List<TodoItem>, visible: List<TodoItem>): List<TodoItem> {
        val byId = LinkedHashMap<Long, TodoItem>()
        for (item in managed) byId.putIfAbsent(item.id, item)
        for (item in visible) byId.putIfAbsent(item.id, item)
        return byId.values.sortedBy { it.startMillis }
    }

    /** 「全部日程」的 EventInfo → 首页卡片用的 TodoItem（保留 repeat / allDay）。 */
    fun fromEventInfo(info: CalendarRepository.EventInfo): TodoItem {
        val minutes = ((info.endMillis - info.startMillis) / 60_000L).toInt().coerceAtLeast(1)
        return TodoItem(
            id = info.id,
            title = info.title,
            startMillis = info.startMillis,
            durationMinutes = minutes,
            note = info.note,
            repeat = info.repeat,
            calendarId = info.calendarId,
            allDay = info.allDay
        )
    }

    /** 首页时间列：全天事件写「全天」，定时事件仍写 HH:mm。 */
    fun timeText(item: TodoItem): String =
        if (item.allDay) "全天" else TimeFormat.clock(item.startMillis)

    /** 首页时长文字：全天事件写「N 天」，定时事件仍写「N 分」；重复后缀两边都保留。 */
    fun durationText(item: TodoItem): String {
        val base = if (item.allDay) "${allDayDays(item.durationMinutes)} 天" else "${item.durationMinutes} 分"
        val repeatSuffix = if (item.repeat == RepeatRule.NONE) "" else " · ${item.repeat.label}"
        return base + repeatSuffix
    }

    /** 全天事件天数：不足一天也算 1 天。 */
    fun allDayDays(durationMinutes: Int): Int =
        ((durationMinutes.coerceAtLeast(0) + 1439) / 1440).coerceAtLeast(1)
}
