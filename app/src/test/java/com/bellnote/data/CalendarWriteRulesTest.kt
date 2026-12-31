package com.bellnote.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.ZoneId

/**
 * 修前复现（红）：安卓旧同步重试/孤儿认领把已有事件挪到目标日历；最小回退插入的全天 DTSTART 未归一。
 * 纯 JVM 决策单测，不依赖 Android 运行时。
 */
class CalendarWriteRulesTest {

    private val target = 99L
    private val eventCal = 7L
    private val orphanCal = 3L

    @Test
    fun `已有事件可读时更新用事件自己的日历`() {
        assertEquals(eventCal, CalendarWriteRules.updateCalendarId(target, eventCal))
    }

    @Test
    fun `读不到事件时更新不写 CALENDAR_ID 以保持原日历`() {
        assertTrue(
            "只写权限/读取异常时不能拿目标日历去更新",
            CalendarWriteRules.updateCalendarId(target, null) <= 0
        )
        assertTrue(
            "事件自己的日历 id 也无效时不写 CALENDAR_ID",
            CalendarWriteRules.updateCalendarId(target, -1L) <= 0
        )
    }

    @Test
    fun `孤儿认领用孤儿事件自己的日历更新`() {
        assertEquals(orphanCal, CalendarWriteRules.updateCalendarId(target, orphanCal))
    }

    @Test
    fun `新插事件仍使用目标日历`() {
        assertEquals(target, CalendarWriteRules.insertCalendarId(target))
        assertTrue("目标日历无效时不新插", CalendarWriteRules.insertCalendarId(-1L) <= 0)
    }

    @Test
    fun `最小回退插入的全天 DTSTART 与 DTEND 同为 UTC 零点口径`() {
        val zone = "Asia/Shanghai"
        // 2027-01-01 本地零点（东八区）= 2026-12-31T16:00Z，并不是 UTC 零点
        val localMidnight = LocalDate.of(2027, 1, 1)
            .atStartOfDay(ZoneId.of(zone)).toInstant().toEpochMilli()
        val spec = TodoSpec(title = "全天", startMillis = localMidnight, durationMinutes = 1440, allDay = true)
        val times = CalendarWriteRules.minimalTimes(spec, zone)
        assertEquals(AllDayDates.eventStart(spec.startMillis, true), times.dtstart)
        assertEquals(AllDayDates.eventEnd(spec.startMillis, spec.durationMinutes, true), times.dtend)
        assertEquals("全天时区应为 UTC", "UTC", times.timezone)
        assertEquals("DTSTART 应落在 UTC 零点", 0L, times.dtstart % AllDayDates.DAY_MILLIS)
        assertEquals("DTEND - DTSTART 应整天", AllDayDates.DAY_MILLIS, times.dtend - times.dtstart)
    }

    @Test
    fun `定时事件最小回退插入保持原值`() {
        val start = 1_800_000_000_000L
        val spec = TodoSpec(title = "定时", startMillis = start, durationMinutes = 30, allDay = false)
        val times = CalendarWriteRules.minimalTimes(spec, "Asia/Shanghai")
        assertEquals(start, times.dtstart)
        assertEquals(start + 30 * 60_000L, times.dtend)
        assertEquals("Asia/Shanghai", times.timezone)
    }
}
