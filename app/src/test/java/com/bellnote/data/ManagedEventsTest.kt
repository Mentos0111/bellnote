package com.bellnote.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 「Bellnote 管理的待办」= own ∪ 活跃账本 eventId 对应事件。
 * 只测纯逻辑（mergeManaged），不碰 Android。
 */
class ManagedEventsTest {

    private fun item(id: Long, start: Long, title: String = "事件$id") = TodoItem(
        id = id,
        title = title,
        startMillis = start,
        durationMinutes = 60,
        note = null,
        repeat = RepeatRule.NONE,
        calendarId = 9L
    )

    @Test
    fun `own 与账本项同 id 不重复且保留 own 那条`() {
        val own = listOf(item(100L, 1_000L, title = "own"))
        val merged = CalendarRepository.mergeManaged(own, setOf(100L)) {
            item(100L, 1_000L, title = "ledger")
        }
        assertEquals(1, merged.size)
        assertEquals(100L, merged[0].id)
        assertEquals("own", merged[0].title)
    }

    @Test
    fun `账本项在 own 之外要出现`() {
        val own = listOf(item(100L, 1_000L))
        val merged = CalendarRepository.mergeManaged(own, setOf(100L, 200L)) {
            item(200L, 2_000L, title = "日历里那条")
        }
        assertEquals(listOf(100L, 200L), merged.map { it.id })
        assertEquals("日历里那条", merged[1].title)
    }

    @Test
    fun `合并结果按开始时间升序`() {
        val own = listOf(item(100L, 3_000L), item(101L, 1_000L))
        val merged = CalendarRepository.mergeManaged(own, setOf(200L, 201L)) { id ->
            if (id == 200L) item(200L, 2_000L) else item(201L, 500L)
        }
        assertEquals(listOf(201L, 101L, 200L, 100L), merged.map { it.id })
        assertTrue(merged.zipWithNext().all { (a, b) -> a.startMillis <= b.startMillis })
    }

    @Test
    fun `取不到的账本 id 不进列表`() {
        val own = listOf(item(100L, 1_000L))
        val merged = CalendarRepository.mergeManaged(own, setOf(100L, 200L, 300L)) { id ->
            if (id == 200L) item(200L, 2_000L) else null
        }
        assertEquals(listOf(100L, 200L), merged.map { it.id })
    }

    @Test
    fun `读取单条抛异常只跳过那一条`() {
        val own = listOf(item(100L, 1_000L))
        val merged = CalendarRepository.mergeManaged(own, setOf(200L, 201L)) { id ->
            if (id == 200L) throw IllegalStateException("读失败") else item(201L, 2_000L)
        }
        assertEquals(listOf(100L, 201L), merged.map { it.id })
    }

    @Test
    fun `非正数 eventId 不当作账本项去读`() {
        val merged = CalendarRepository.mergeManaged(emptyList(), setOf(-1L, 0L, 300L)) { id ->
            item(id, 1_000L)
        }
        assertEquals(listOf(300L), merged.map { it.id })
    }
}
