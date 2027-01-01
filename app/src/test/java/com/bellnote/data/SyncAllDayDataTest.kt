package com.bellnote.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.ZonedDateTime

/** 跨设备同步全天属性：账本/模型/日历字段/迁移/编辑保存的纯 JVM 回归。 */
class SyncAllDayDataTest {

    private val start = 1_800_000_000_000L
    private val day = 86_400_000L

    private fun mainSource(relative: String): String {
        val file = listOf(File("src/main/java/com/bellnote/$relative"), File("app/src/main/java/com/bellnote/$relative"))
            .firstOrNull { it.isFile }
        assertNotNull("找不到源文件 $relative", file)
        return file!!.readText()
    }

    @Test
    fun `TodoSpec allDay 默认 false 并沿 TodoItem toSpec 保留`() {
        assertFalse(TodoSpec("标题", start, 30).allDay)
        val spec = TodoSpec("全天", start, 1440, null, RepeatRule.NONE, allDay = true)
        assertTrue(spec.allDay)
        val item = TodoItem(1L, "全天", start, 1440, null, RepeatRule.NONE, 9L, allDay = true)
        assertTrue(item.toSpec().allDay)
        assertFalse(TodoItem(1L, "定时", start, 30, null, RepeatRule.NONE, 9L).toSpec().allDay)
    }

    @Test
    fun `LocalTodo allDay 默认 false 并沿 toSpec 保留`() {
        val plain = LocalTodo(1L, "定时", start, 30, null, RepeatRule.NONE, 5L, SOURCE_MANUAL)
        assertFalse(plain.allDay)
        assertFalse(plain.toSpec().allDay)
        val allDay = LocalTodo(1L, "全天", start, 1440, null, RepeatRule.NONE, 5L, SOURCE_MANUAL, allDay = true)
        assertTrue(allDay.allDay)
        assertTrue(allDay.toSpec().allDay)
    }

    @Test
    fun `纳入管理保留全天并按整天口径`() {
        val spec = AdoptSpec.from("全天", start + 3_600_000L, start + 3_600_000L + day, null, RepeatRule.NONE, allDay = true)
        assertTrue(spec.allDay)
        assertEquals(1440, spec.durationMinutes)
        assertEquals(AllDayDates.utcStart(spec.startMillis), spec.startMillis)
    }

    @Test
    fun `SpecDiff 与对账都看得见全天变化`() {
        val item = TodoItem(1L, "标题", start, 1440, null, RepeatRule.NONE, 9L, allDay = true)
        val timed = TodoSpec("标题", start, 1440, null, RepeatRule.NONE)
        assertTrue(SpecDiff.differs(item, timed))
        val localTimed = LocalTodo(1L, "标题", start, 1440, null, RepeatRule.NONE, 9L, SOURCE_MANUAL)
        val localAllDay = localTimed.copy(allDay = true)
        assertTrue(Reconciler.compare(listOf(localAllDay), listOf(item)).isEmpty())
        assertTrue(Reconciler.compare(listOf(localTimed), listOf(item)).any { it.detail.contains("全天") })
    }

    @Test
    fun `账本升级 v5 加列可重复且旧行默认非全天`() {
        assertEquals(5, TodoStoreMigrator.VERSION)
        val sql = TodoStoreMigrator.addAllDayColumnSql(setOf("id", "title", "sync_id"))
        assertNotNull(sql)
        assertTrue(sql!!.contains("ADD COLUMN all_day INTEGER NOT NULL DEFAULT 0"))
        assertNull("列已存在时不再 ALTER（重试/重复迁移安全）", TodoStoreMigrator.addAllDayColumnSql(setOf("id", "all_day")))
    }

    @Test
    fun `全天日期统一为逻辑日期的 UTC 零点`() {
        val zone = ZoneId.of("Asia/Shanghai")
        val localMidnight = ZonedDateTime.of(2027, 1, 1, 0, 0, 0, 0, zone).toInstant().toEpochMilli()
        val utcMidnight = ZonedDateTime.of(2027, 1, 1, 0, 0, 0, 0, ZoneOffset.UTC).toInstant().toEpochMilli()
        assertEquals(utcMidnight, AllDayDates.utcStart(localMidnight, zone))
        assertEquals(utcMidnight, AllDayDates.utcStart(utcMidnight, zone))
        assertEquals(utcMidnight + 2 * day, AllDayDates.eventEnd(localMidnight, 2 * 1440, allDay = true, zone = zone))
        assertEquals("UTC", AllDayDates.timeZoneId(true, "Asia/Shanghai"))
        assertEquals("Asia/Shanghai", AllDayDates.timeZoneId(false, "Asia/Shanghai"))
        assertEquals(3, AllDayDates.wholeDays(2 * 1440 + 1))
        assertEquals(1440, AllDayDates.wholeDays(1) * 0 + AllDayDates.wholeDayMinutes(1))
    }

    @Test
    fun `安卓主链路接线都带上全天`() {
        val engine = mainSource("sync/SyncEngine.kt")
        assertTrue(engine.contains("row.title, row.startMillis, row.durationMinutes, row.note, row.repeat.name, true,\n            allDay = row.allDay"))
        assertTrue(engine.contains("allDay = c.allDay"))
        assertTrue(engine.contains("SyncBellnoteAllDay.filterOutgoingVersions"))
        val hook = mainSource("sync/SyncLocalHook.kt")
        assertTrue(hook.contains("allDay = row.allDay"))
        assertTrue(hook.contains("allDay = spec.allDay"))
        val store = mainSource("data/TodoStore.kt")
        assertTrue(store.contains("put(COL_ALL_DAY, if (spec.allDay) 1 else 0)"))
        assertTrue(store.contains("DB_VERSION = 5"))
        val repo = mainSource("data/CalendarRepository.kt")
        assertTrue(repo.contains("put(Events.ALL_DAY, if (spec.allDay) 1 else 0)"))
        assertTrue(repo.contains("put(Events.ALL_DAY, if (content.allDay) 1 else 0)"))
        val edit = mainSource("ui/EditActivity.kt")
        assertTrue(edit.contains("allDay = editingAllDay"))
    }
}
