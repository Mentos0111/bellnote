package com.bellnote.data

import org.junit.Assert.assertEquals
import org.junit.Test

/** 纳入管理：账本里的字段口径（重复规则保留、时长向下取整至少 1 分钟）。 */
class AdoptSpecTest {

    private val start = 1_767_225_600_000L

    @Test
    fun `纳入保留原来的重复规则`() {
        val weekly = AdoptSpec.from(
            title = "周会",
            startMillis = start,
            endMillis = start + 30 * 60_000L,
            note = "带电脑",
            repeat = RepeatRule.WEEKLY
        )
        assertEquals(RepeatRule.WEEKLY, weekly.repeat)
        assertEquals("周会", weekly.title)
        assertEquals("带电脑", weekly.note)
        assertEquals(30, weekly.durationMinutes)
        assertEquals(RepeatRule.WEEKLY, weekly.copy().repeat)
    }

    @Test
    fun `重复事件经 EventDuration 算出的 endMillis 纳入后时长正确`() {
        val duration = EventDuration.fromFields(start, start, "FREQ=WEEKLY", "PT30M")
        val weekly = AdoptSpec.from("周会", start, start + duration * 60_000L, null, RepeatRule.WEEKLY)
        assertEquals(30, weekly.durationMinutes)
        assertEquals(RepeatRule.WEEKLY, weekly.repeat)
    }

    @Test
    fun `不重复的事件纳入后仍是不重复`() {
        val once = AdoptSpec.from("交作业", start, start + 15 * 60_000L, null, RepeatRule.NONE)
        assertEquals(RepeatRule.NONE, once.repeat)
        assertEquals(15, once.durationMinutes)
    }

    @Test
    fun `非整分钟时长向下取整且最少 1 分钟`() {
        val ninety = AdoptSpec.from("九十秒", start, start + 90_000L, null, RepeatRule.DAILY)
        assertEquals(1, ninety.durationMinutes)
        assertEquals(RepeatRule.DAILY, ninety.repeat)
        val noEnd = AdoptSpec.from("缺结束时间", start, start, null, RepeatRule.NONE)
        assertEquals(1, noEnd.durationMinutes)
    }
}
