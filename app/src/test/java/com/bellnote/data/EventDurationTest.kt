package com.bellnote.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** 重复事件（DTEND 为空、时长在 DURATION）读取时长；纳入后对账不再误报（3.22.4）。 */
class EventDurationTest {
    private val start = 1_767_225_600_000L

    @Test
    fun `重复事件从 DURATION 读时长`() {
        assertEquals(30, EventDuration.fromFields(start, start, "FREQ=WEEKLY", "PT30M"))
        assertEquals(90, EventDuration.fromFields(start, start, "FREQ=DAILY", "PT1H30M"))
        assertEquals(1440, EventDuration.fromFields(start, start, "FREQ=WEEKLY", "P1D"))
    }

    @Test
    fun `非重复事件用结束减开始且最少 1 分钟`() {
        assertEquals(30, EventDuration.fromFields(start, start + 30 * 60_000L, null, null))
        assertEquals(1, EventDuration.fromFields(start, start + 90_000L, null, null))
        assertEquals(1, EventDuration.fromFields(start, start + 1_000L, null, null))
    }

    @Test
    fun `缺失时长回落默认值`() {
        assertEquals(DEFAULT_DURATION_MINUTES, EventDuration.fromFields(start, start, "FREQ=WEEKLY", null))
        assertEquals(DEFAULT_DURATION_MINUTES, EventDuration.fromFields(start, start, null, null))
    }

    @Test
    fun `重复事件纳入后与日历侧对账零差异`() {
        val dur = EventDuration.fromFields(start, start, "FREQ=WEEKLY", "PT30M")
        val end = start + dur * 60_000L
        val spec = AdoptSpec.from("周会", start, end, "带电脑", RepeatRule.WEEKLY)
        val local = LocalTodo(
            id = 1L, title = spec.title, startMillis = spec.startMillis,
            durationMinutes = spec.durationMinutes, note = spec.note,
            repeat = spec.repeat, eventId = 100L, source = SOURCE_NTFY
        )
        val calendar = TodoItem(
            id = 100L, title = "周会", startMillis = start, durationMinutes = 30,
            note = "带电脑", repeat = RepeatRule.WEEKLY, calendarId = 9L
        )
        assertTrue(Reconciler.compare(listOf(local), listOf(calendar)).isEmpty())
    }
}
