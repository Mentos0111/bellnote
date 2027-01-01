package com.bellnote.data

import java.time.Instant
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZoneOffset

/**
 * 全天事件的统一日期口径（安卓 ↔ 鸿蒙 ↔ 账本 ↔ 同步内容）：
 * 全天事件存成「该逻辑日期的 UTC 零点」，时长按整天数（×1440 分钟）保存。
 *
 * 为什么要统一：Android CalendarContract 全天事件通常用 UTC 零点，个别厂商和鸿蒙 CalendarKit
 * 可能给本地零点；只比较毫秒会让同一「1 月 1 日」在不同设备上对不上、被当成改动反复写。
 * 读取时两种零点都认，写出时一律用 UTC 零点。真机上是否仍差一天见回执残余。
 */
object AllDayDates {
    const val DAY_MILLIS = 86_400_000L
    const val MINUTES_PER_DAY = 1440

    /** 逻辑日期 → 该日期的 UTC 零点。UTC 零点直接用；否则按 [zone] 的本地日期取那一天。 */
    fun utcStart(millis: Long, zone: ZoneId = ZoneId.systemDefault()): Long {
        val utc = Instant.ofEpochMilli(millis).atZone(ZoneOffset.UTC)
        val date = if (utc.toLocalTime() == LocalTime.MIDNIGHT) utc.toLocalDate()
        else Instant.ofEpochMilli(millis).atZone(zone).toLocalDate()
        return date.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
    }

    /** 全天时长归整到整天（至少 1 天）：不是整天数的旧数据按向上取整保守扩到覆盖原范围。 */
    fun wholeDays(durationMinutes: Int): Int {
        if (durationMinutes <= 1) return 1
        return ((durationMinutes + MINUTES_PER_DAY - 1) / MINUTES_PER_DAY).coerceAtLeast(1)
    }

    fun wholeDayMinutes(durationMinutes: Int): Int = wholeDays(durationMinutes) * MINUTES_PER_DAY

    /** 写系统日历用的开始：全天用 UTC 零点，定时原样。 */
    fun eventStart(startMillis: Long, allDay: Boolean): Long = if (allDay) utcStart(startMillis) else startMillis

    /** 写系统日历用的结束：全天用 UTC 零点 + 整天数（不含结束日当天），定时原样。 */
    fun eventEnd(startMillis: Long, durationMinutes: Int, allDay: Boolean,
                 zone: ZoneId = ZoneId.systemDefault()): Long =
        if (allDay) utcStart(startMillis, zone) + wholeDays(durationMinutes) * DAY_MILLIS
        else startMillis + durationMinutes * 60_000L

    /** 写系统日历用的时区：全天用 UTC，定时用本机时区。 */
    fun timeZoneId(allDay: Boolean, localZone: String): String = if (allDay) "UTC" else localZone
}
