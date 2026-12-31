package com.bellnote.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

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
    fun `DURATION 支持周与秒`() {
        assertEquals(10080, EventDuration.fromFields(start, start, "FREQ=WEEKLY", "P1W"))
        assertEquals(10080, EventDuration.parseRfc("P1W"))
        assertEquals(10080, EventDuration.parseRfc("p1w"))
        // 周 + 天/时/分混写
        assertEquals(10080 + 1440 + 60 + 1, EventDuration.parseRfc("P1W1DT1H1M"))
        // 秒：至少按 1 分钟计，零头向上取整，不因不足 1 分钟掉回默认 5 分钟
        assertEquals(1, EventDuration.parseRfc("PT30S"))
        assertEquals(1, EventDuration.parseRfc("PT1S"))
        assertEquals(1, EventDuration.parseRfc("PT59S"))
        assertEquals(1, EventDuration.parseRfc("PT60S"))
        assertEquals(2, EventDuration.parseRfc("PT90S"))
        assertEquals(2, EventDuration.parseRfc("PT1M30S"))
        // 旧语义不变
        assertEquals(30, EventDuration.parseRfc("PT30M"))
        assertEquals(90, EventDuration.parseRfc("PT1H30M"))
        assertEquals(1440, EventDuration.parseRfc("P1D"))
        assertEquals(DEFAULT_DURATION_MINUTES, EventDuration.parseRfc("PT0S"))
        assertEquals(DEFAULT_DURATION_MINUTES, EventDuration.parseRfc("P0W"))
        assertEquals(DEFAULT_DURATION_MINUTES, EventDuration.parseRfc("garbage"))
        assertEquals(DEFAULT_DURATION_MINUTES, EventDuration.parseRfc(null))
    }

    @Test
    fun `RRULE 在而 DURATION 缺失或非法时回落 DTEND 差值`() {
        val end = start + 45 * 60_000L
        // 缺失
        assertEquals(45, EventDuration.fromFields(start, end, "FREQ=WEEKLY", null))
        assertEquals(45, EventDuration.fromFields(start, end, "FREQ=WEEKLY", ""))
        // 解析不出 / 非正
        assertEquals(45, EventDuration.fromFields(start, end, "FREQ=WEEKLY", "garbage"))
        assertEquals(45, EventDuration.fromFields(start, end, "FREQ=WEEKLY", "PT0M"))
        assertEquals(45, EventDuration.fromFields(start, end, "FREQ=WEEKLY", "PT0S"))
        // 差值不足 1 分钟按 1 分钟
        assertEquals(1, EventDuration.fromFields(start, start + 90_000L, "FREQ=WEEKLY", null))
        assertEquals(1, EventDuration.fromFields(start, start + 1_000L, "FREQ=WEEKLY", "PT0M"))
        // DURATION 有效时仍以 DURATION 为准（不被 DTEND 覆盖）
        assertEquals(30, EventDuration.fromFields(start, end, "FREQ=WEEKLY", "PT30M"))
        assertEquals(10080, EventDuration.fromFields(start, start + 86_400_000L, "FREQ=WEEKLY", "P1W"))
        // 没有可用 DTEND（等于/早于开始）才回落默认 5 分钟
        assertEquals(DEFAULT_DURATION_MINUTES, EventDuration.fromFields(start, start, "FREQ=WEEKLY", null))
        assertEquals(DEFAULT_DURATION_MINUTES, EventDuration.fromFields(start, start - 60_000L, "FREQ=WEEKLY", "PT0M"))
        // 非重复事件仍按原规则
        assertEquals(45, EventDuration.fromFields(start, end, null, null))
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

    @Test
    fun `编辑已有两天全天事件未改时长保留2880`() {
        assertEquals(2880, EventDuration.resolveEditDuration("2880", 2880))
        assertEquals(4320, EventDuration.resolveEditDuration("4320", 4320))
        // 全天结束日期仍按整天算：2 天 = UTC 零点 + 2 天，不会被截成 1 天。
        assertEquals(
            AllDayDates.utcStart(start) + 2 * AllDayDates.DAY_MILLIS,
            AllDayDates.eventEnd(start, EventDuration.resolveEditDuration("2880", 2880), allDay = true)
        )
        assertEquals(2, AllDayDates.wholeDays(2880))
        assertEquals(2880, AllDayDates.wholeDayMinutes(2880))
    }

    @Test
    fun `编辑已有事件改了时长仍按5到1440上限`() {
        assertEquals(1440, EventDuration.resolveEditDuration("2000", 2880))
        assertEquals(5, EventDuration.resolveEditDuration("3", 2880))
        assertEquals(5, EventDuration.resolveEditDuration("0", 2880))
        assertEquals(60, EventDuration.resolveEditDuration("abc", 2880))
        assertEquals(60, EventDuration.resolveEditDuration("", 2880))
    }

    @Test
    fun `新建日程仍按5到1440上限与默认60`() {
        assertEquals(1440, EventDuration.resolveEditDuration("2880", null))
        assertEquals(5, EventDuration.resolveEditDuration("3", null))
        assertEquals(60, EventDuration.resolveEditDuration("abc", null))
        assertEquals(60, EventDuration.resolveEditDuration("", null))
        assertEquals(60, EventDuration.resolveEditDuration("60", null))
    }

    @Test
    fun `普通定时事件未改时长保持不变`() {
        assertEquals(30, EventDuration.resolveEditDuration("30", 30))
        assertEquals(1440, EventDuration.resolveEditDuration("1440", 1440))
        assertEquals(31, EventDuration.resolveEditDuration("31", 30))
        assertEquals(30, EventDuration.resolveEditDuration(" 30 ", 30))
    }

    @Test
    fun `已有日程原始时长低于5但未改时不被上限改写`() {
        assertEquals(3, EventDuration.resolveEditDuration("3", 3))
        assertEquals(5, EventDuration.resolveEditDuration("4", 3))
    }

    @Test
    fun `编辑页保存接入纯函数并记录打开时的原始时长`() {
        val file = listOf(File("src/main/java/com/bellnote/ui/EditActivity.kt"), File("app/src/main/java/com/bellnote/ui/EditActivity.kt"))
            .firstOrNull { it.isFile }
        assertTrue("找不到 EditActivity.kt", file != null)
        val source = file!!.readText()
        assertTrue(source.contains("originalDurationMinutes = intent.getIntExtra(EXTRA_DURATION, DEFAULT_DURATION_MINUTES)"))
        assertTrue(source.contains("originalDurationMinutes = item.durationMinutes"))
        assertTrue(source.contains("EventDuration.resolveEditDuration(etDuration.text.toString(), originalDurationMinutes)"))
    }
}
