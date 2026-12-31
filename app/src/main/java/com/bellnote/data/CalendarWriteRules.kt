package com.bellnote.data

/**
 * 写系统日历时的纯决策（仅 JVM 可测）。
 *
 * 背景：`CalendarRepository.updateEvent` → `eventValues` 在 calendarId>0 时会写 `Events.CALENDAR_ID`；
 * 安卓旧同步重试与孤儿认领曾把默认/目标日历 id 传进去，导致用户切换过目标日历（或手动挪过事件）后，
 * 已有事件被改回目标日历。规则：更新已有事件绝不换本，新插才写目标日历。
 */
object CalendarWriteRules {
    /** 系统日历「最小字段」回退插入用到的开始/结束/时区。 */
    data class MinimalTimes(val dtstart: Long, val dtend: Long, val timezone: String)

    /**
     * 更新已有事件时传给 updateEvent 的 calendarId。
     * - 读到事件：用事件自己的 calendarId；
     * - 读不到（只有写权限/读取异常）或事件自己的 id 也无效：返回 0（<=0），eventValues 不写 CALENDAR_ID，保持原日历。
     *
     * [targetCalendarId] 只保留作对照参数，不再参与更新已有事件（新插由 [insertCalendarId] 负责）。
     */
    @Suppress("UNUSED_PARAMETER")
    fun updateCalendarId(targetCalendarId: Long, eventCalendarId: Long?): Long =
        if (eventCalendarId != null && eventCalendarId > 0) eventCalendarId else 0L

    /** 新插事件仍使用目标日历 id；<=0 时传回原值让调用方按原逻辑拒绝新插。 */
    fun insertCalendarId(targetCalendarId: Long): Long = targetCalendarId

    /**
     * 系统日历「最小字段」回退插入的取值：DTSTART/DTEND/时区统一走 [AllDayDates]，
     * 与正常路径 `eventValues` 的全天 UTC 零点口径一致。
     */
    fun minimalTimes(spec: TodoSpec, localZone: String): MinimalTimes = MinimalTimes(
        dtstart = AllDayDates.eventStart(spec.startMillis, spec.allDay),
        dtend = AllDayDates.eventEnd(spec.startMillis, spec.durationMinutes, spec.allDay),
        timezone = AllDayDates.timeZoneId(spec.allDay, localZone)
    )
}
