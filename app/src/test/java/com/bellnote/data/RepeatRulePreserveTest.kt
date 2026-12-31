package com.bellnote.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 更新已有重复事件时保留原 RRULE 细节（不把 BYDAY/INTERVAL/UNTIL 等缩成只有频率）；
 * 频率改变写新规则、改不重复清空、新增写标准频率规则。
 */
class RepeatRulePreserveTest {
    private val fullWeekly = "FREQ=WEEKLY;BYDAY=MO,WE;INTERVAL=2;UNTIL=20271231T000000Z"

    @Test
    fun `频率未变保留原 RRULE 全文`() {
        assertEquals(fullWeekly, RepeatRule.rruleForUpdate(fullWeekly, RepeatRule.WEEKLY))
        assertEquals(
            "FREQ=WEEKLY;BYDAY=MO,WE;INTERVAL=2",
            RepeatRule.rruleForUpdate("FREQ=WEEKLY;BYDAY=MO,WE;INTERVAL=2", RepeatRule.WEEKLY)
        )
        // 字段顺序不同也只看 FREQ 判断频率，写回的是原文（不重排、不摘要）
        val reordered = "INTERVAL=2;BYDAY=MO,WE;FREQ=WEEKLY"
        assertEquals(reordered, RepeatRule.rruleForUpdate(reordered, RepeatRule.WEEKLY))
        // 各频率通用
        assertEquals("FREQ=DAILY;INTERVAL=3", RepeatRule.rruleForUpdate("FREQ=DAILY;INTERVAL=3", RepeatRule.DAILY))
        assertEquals("FREQ=MONTHLY;BYDAY=MO", RepeatRule.rruleForUpdate("FREQ=MONTHLY;BYDAY=MO", RepeatRule.MONTHLY))
        assertEquals("FREQ=YEARLY;COUNT=2", RepeatRule.rruleForUpdate("FREQ=YEARLY;COUNT=2", RepeatRule.YEARLY))
    }

    @Test
    fun `频率改变写新的标准规则`() {
        assertEquals("FREQ=DAILY", RepeatRule.rruleForUpdate(fullWeekly, RepeatRule.DAILY))
        assertEquals("FREQ=MONTHLY", RepeatRule.rruleForUpdate("FREQ=WEEKLY;BYDAY=MO", RepeatRule.MONTHLY))
        assertEquals("FREQ=YEARLY", RepeatRule.rruleForUpdate("FREQ=WEEKLY;INTERVAL=2", RepeatRule.YEARLY))
        assertEquals("FREQ=WEEKLY", RepeatRule.rruleForUpdate("FREQ=DAILY;INTERVAL=3", RepeatRule.WEEKLY))
    }

    @Test
    fun `改为不重复返回 null 由更新路径清空`() {
        assertNull(RepeatRule.rruleForUpdate(fullWeekly, RepeatRule.NONE))
        assertNull(RepeatRule.rruleForUpdate("FREQ=DAILY", RepeatRule.NONE))
        assertNull(RepeatRule.rruleForUpdate(null, RepeatRule.NONE))
    }

    @Test
    fun `新增事件与原来不重复时写标准频率规则`() {
        assertEquals("FREQ=WEEKLY", RepeatRule.rruleForUpdate(null, RepeatRule.WEEKLY))
        assertEquals("FREQ=WEEKLY", RepeatRule.rruleForUpdate("", RepeatRule.WEEKLY))
        assertEquals("FREQ=WEEKLY", RepeatRule.rruleForUpdate("   ", RepeatRule.WEEKLY))
        assertEquals("FREQ=DAILY", RepeatRule.rruleForUpdate("FREQ=WEEKLY", RepeatRule.DAILY))
        // 原 RRULE 解析不出频率（如 HOURLY）不能当「同频率保留」，按新规则写
        assertEquals("FREQ=WEEKLY", RepeatRule.rruleForUpdate("FREQ=HOURLY", RepeatRule.WEEKLY))
    }

    @Test
    fun `fromRaw 能识别含 INTERVAL BYDAY UNTIL 的完整 RRULE`() {
        assertEquals(RepeatRule.WEEKLY, RepeatRule.fromRaw(fullWeekly))
        assertEquals(RepeatRule.WEEKLY, RepeatRule.fromRaw("FREQ=WEEKLY;BYDAY=MO,WE"))
        assertEquals(RepeatRule.WEEKLY, RepeatRule.fromRaw("BYDAY=MO,WE;INTERVAL=2;FREQ=WEEKLY"))
        assertEquals(RepeatRule.DAILY, RepeatRule.fromRaw("FREQ=DAILY;INTERVAL=2"))
        assertEquals(RepeatRule.MONTHLY, RepeatRule.fromRaw("FREQ=MONTHLY;BYDAY=MO"))
        assertEquals(RepeatRule.YEARLY, RepeatRule.fromRaw("FREQ=YEARLY;UNTIL=20271231T000000Z"))
        assertEquals(RepeatRule.NONE, RepeatRule.fromRaw("FREQ=HOURLY"))
        // 只有 BYDAY/INTERVAL/UNTIL、没有 FREQ 的半截 RRULE 不能因 BYDAY 里的 day 被当成每天
        assertEquals(RepeatRule.NONE, RepeatRule.fromRaw("BYDAY=MO,WE"))
        assertEquals(RepeatRule.NONE, RepeatRule.fromRaw("INTERVAL=2;BYDAY=MO,WE"))
        assertEquals(RepeatRule.NONE, RepeatRule.fromRaw("UNTIL=20271231T000000Z"))
        // 人类写法与旧测试不变
        assertEquals(RepeatRule.WEEKLY, RepeatRule.fromRaw("weekly"))
        assertEquals(RepeatRule.DAILY, RepeatRule.fromRaw("每天"))
        assertEquals(RepeatRule.NONE, RepeatRule.fromRaw("不重复"))
    }

    @Test
    fun `更新路径接线保留原 RRULE 且降级重试也一致`() {
        val file = listOf(
            File("src/main/java/com/bellnote/data/CalendarRepository.kt"),
            File("app/src/main/java/com/bellnote/data/CalendarRepository.kt")
        ).firstOrNull { it.isFile }
        assertTrue("找不到 CalendarRepository.kt", file != null)
        val source = file!!.readText()
        // 先读当前 RRULE 原文，再用纯决策算出要写的规则
        assertTrue(source.contains("val existingRrule = readRrule(eventId)"))
        assertTrue(source.contains("val rruleToWrite = RepeatRule.rruleForUpdate(existingRrule, spec.repeat)"))
        // 主路径与降级重试都必须写决策结果，否则降级时又退回只写频率
        assertTrue(source.contains("private fun eventValuesForUpdate("))
        assertTrue(source.contains("put(Events.RRULE, rruleToWrite)"))
        val updateFn = source.substringAfter("fun updateEvent(").substringBefore("fun deleteEvent(")
        assertTrue(updateFn.contains("eventValuesForUpdate(spec, calendarId, rruleToWrite)"))
        assertTrue(source.contains("putNull(Events.RRULE)"))
        assertTrue(source.contains("putNull(Events.DURATION)"))
        // 新增路径（insertWithFallback/eventValues）仍写标准频率规则，不受影响
        assertTrue(source.contains("put(Events.RRULE, spec.repeat.rrule)"))
    }
}
