package com.bellnote.data

import com.bellnote.util.TimeFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 首页「全部可写日历」纯逻辑测试：
 * - managed（own ∪ 已纳入，不受时间范围限制）∪ 范围内全部可写日历事件
 * - EventInfo → TodoItem（allDay / repeat）
 * - 全天卡片文案（全天 / N 天，不出现 08:00）
 */
class HomeEventsTest {

    private fun todo(
        id: Long,
        start: Long,
        title: String = "事件$id",
        minutes: Int = 60,
        repeat: RepeatRule = RepeatRule.NONE,
        allDay: Boolean = false
    ) = TodoItem(
        id = id,
        title = title,
        startMillis = start,
        durationMinutes = minutes,
        note = null,
        repeat = repeat,
        calendarId = 9L,
        allDay = allDay
    )

    private fun info(
        id: Long,
        start: Long,
        end: Long,
        allDay: Boolean = false,
        repeat: RepeatRule = RepeatRule.NONE,
        isOwn: Boolean = false
    ) = CalendarRepository.EventInfo(
        id = id,
        title = "日历事件$id",
        startMillis = start,
        endMillis = end,
        calendarId = 77L,
        calendarName = "系统日历",
        isOwn = isOwn,
        allDay = allDay,
        note = null,
        repeat = repeat
    )

    @Test
    fun `普通系统日历事件在范围内进入首页并集`() {
        val now = System.currentTimeMillis()
        val visible = listOf(info(501L, now + 3_600_000L, now + 7_200_000L))
            .map { HomeEvents.fromEventInfo(it) }

        val home = HomeEvents.merge(emptyList(), visible)

        assertEquals(listOf(501L), home.map { it.id })
        assertFalse(home[0].allDay)
        assertEquals(60, home[0].durationMinutes)
    }

    @Test
    fun `自家旧待办不在时间窗内也不消失`() {
        val old = todo(100L, 1_000L, title = "很早的重复待办", repeat = RepeatRule.WEEKLY)
        val home = HomeEvents.merge(listOf(old), emptyList())

        assertEquals(listOf(100L), home.map { it.id })
        assertEquals("很早的重复待办", home[0].title)
        assertEquals(RepeatRule.WEEKLY, home[0].repeat)
    }

    @Test
    fun `并集按 id 去重且 managed 优先并按开始时间升序`() {
        val managed = listOf(todo(2L, 200L, title = "managed"))
        val visible = listOf(
            todo(2L, 999L, title = "visible"),
            todo(1L, 100L),
            todo(3L, 50L)
        )

        val home = HomeEvents.merge(managed, visible)

        assertEquals(listOf(3L, 1L, 2L), home.map { it.id })
        assertEquals("managed", home.first { it.id == 2L }.title)
        assertTrue(home.zipWithNext().all { (a, b) -> a.startMillis <= b.startMillis })
    }

    @Test
    fun `EventInfo 转 TodoItem 带 allDay 和 repeat 和时长`() {
        val start = 1_700_000_000_000L
        val item = HomeEvents.fromEventInfo(
            info(7L, start, start + 2 * 86_400_000L, allDay = true, repeat = RepeatRule.WEEKLY)
        )

        assertEquals(7L, item.id)
        assertEquals("日历事件7", item.title)
        assertEquals(start, item.startMillis)
        assertEquals(2 * 1440, item.durationMinutes)
        assertEquals(77L, item.calendarId)
        assertTrue(item.allDay)
        assertEquals(RepeatRule.WEEKLY, item.repeat)
    }

    @Test
    fun `EventInfo 非全天默认 allDay false 且 repeat none`() {
        val start = 1_700_000_000_000L
        val item = HomeEvents.fromEventInfo(info(8L, start, start + 90_000L))

        assertFalse(item.allDay)
        assertEquals(RepeatRule.NONE, item.repeat)
        assertEquals(1, item.durationMinutes)
    }

    @Test
    fun `全天卡片显示全天与天数而不是点钟`() {
        val oneDay = todo(1L, 1_700_000_000_000L, minutes = 1440, allDay = true)
        val threeDays = todo(2L, 1_700_000_000_000L, minutes = 3 * 1440, allDay = true)

        assertEquals("全天", HomeEvents.timeText(oneDay))
        assertEquals("1 天", HomeEvents.durationText(oneDay))
        assertEquals("3 天", HomeEvents.durationText(threeDays))
        assertFalse(HomeEvents.timeText(oneDay).contains(":"))
        assertFalse(HomeEvents.durationText(oneDay).contains("分"))
    }

    @Test
    fun `全天时长不足一天也算一天`() {
        assertEquals(1, HomeEvents.allDayDays(0))
        assertEquals(1, HomeEvents.allDayDays(5))
        assertEquals(1, HomeEvents.allDayDays(1440))
        assertEquals(2, HomeEvents.allDayDays(1441))
        assertEquals(2, HomeEvents.allDayDays(2880))
    }

    @Test
    fun `全天重复事件保留重复后缀`() {
        val item = todo(3L, 1_700_000_000_000L, minutes = 2 * 1440, repeat = RepeatRule.DAILY, allDay = true)

        assertEquals("2 天 · 每天", HomeEvents.durationText(item))
    }

    @Test
    fun `定时卡片文案保持原样`() {
        val start = 1_700_000_000_000L
        val plain = todo(4L, start)
        val weekly = todo(5L, start, repeat = RepeatRule.WEEKLY)

        assertEquals(TimeFormat.clock(start), HomeEvents.timeText(plain))
        assertEquals("60 分", HomeEvents.durationText(plain))
        assertEquals("60 分 · 每周", HomeEvents.durationText(weekly))
    }
}
