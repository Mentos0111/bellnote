package com.bellnote.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 2026-12-23：本机删掉后，旧快照（同一 todoId、旧内容）再被拉回来时，合并结果必须仍是墓碑，不能复活。 */
class SyncDeleteTombstoneTest {

    private val devA = "a".repeat(32)
    private val todoId = "1".repeat(32)

    private fun content(note: String): TodoContent =
        TodoContent("交作业", 1_800_000_000_000L, 60, note, "NONE", true).normalized()

    @Test
    fun localTombstone_beats_same_id_old_content_after_reimport() {
        val ledger = SyncLedger()
        ledger.localVersion(todoId, content("第一版"), devA, 1L)
        val oldSnapshot = ledger.all()
        ledger.localVersion(todoId, Tombstone.of(content("第一版")), devA, 2L)

        // 模拟同步时又收到一条旧快照（同一 todoId 的旧内容）
        val plan = ImportPlanner.plan(ledger.all(), emptyList(), oldSnapshot, devA)
        assertEquals(1, plan.outcomes.size)
        val outcome = plan.outcomes[0]
        assertFalse(outcome.conflict)
        assertNull("旧内容不能把已删的事项复活", outcome.content)
        assertTrue(outcome.heads.all { !it.content.present })
    }
}
