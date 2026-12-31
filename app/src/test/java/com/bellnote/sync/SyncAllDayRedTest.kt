package com.bellnote.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 修前复现（红）：Bellnote 自己的全天待办应能通过校验、编解码往返保留 allDay、墓碑保留 allDay。
 * 当前校验把 bellnote+allDay 判 bad-kind，这三条在修前必然失败。
 */
class SyncAllDayRedTest {

    private val devA = "a".repeat(32)
    private val todoId = "1".repeat(32)
    private val start = 1_800_000_000_000L
    private val day = 86_400_000L

    private fun allDayContent(): TodoContent = TodoContent(
        title = "全天待办",
        startMillis = start,
        durationMinutes = 1440,
        note = null,
        repeat = "NONE",
        present = true,
        kind = TodoContent.KIND_BELLNOTE,
        allDay = true
    ).normalized()

    private fun version(c: TodoContent) = SyncVersion(todoId, devA, 1L, mapOf(devA to 1L), c)

    @Test
    fun `bellnote 全天内容应通过校验`() {
        assertNull(SyncValidate.content(allDayContent()))
    }

    @Test
    fun `bellnote 全天快照往返保留全天`() {
        val v = version(allDayContent())
        val bytes = SyncSnapshot.encode(listOf(v))
        assertEquals("bellnote+allDay 不是 v1 形状，应编成 v2", SyncSnapshot.FORMAT_VERSION_V2, SyncSnapshot.formatVersionOf(bytes))
        val back = SyncSnapshot.decode(bytes).single()
        assertTrue(back.content.allDay)
        assertEquals(1440, back.content.durationMinutes)
        assertEquals(start + day, start + back.content.durationMinutes * 60_000L)
    }

    @Test
    fun `bellnote 全天墓碑保留全天并通过校验`() {
        val tomb = Tombstone.of(allDayContent())
        assertTrue("全天待办的墓碑要继续带 allDay，旧版才不会被它误判成新记录", tomb.allDay)
        assertNull(SyncValidate.content(tomb))
    }
}
