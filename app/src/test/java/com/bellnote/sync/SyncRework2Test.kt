package com.bellnote.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 第二轮复核返工（B1 预检 + 长内容删除、R1/R2 的纯逻辑部分）的回归。 */
class SyncRework2Test {
    private val devA = "a".repeat(32)
    private val devB = "b".repeat(32)
    private val todo1 = "1".repeat(32)
    private val t0 = 1_800_000_000_000L

    private fun c(title: String = "标题", note: String? = null) =
        TodoContent(title, t0, 30, note, "NONE", true).normalized()

    private fun conflictLedger(): SyncLedger {
        val base = SyncLedger(); base.localVersion(todo1, c(note = "底稿"), devA, 1L)
        val a = SyncLedger(base.all()); a.localVersion(todo1, c(note = "A"), devA, 2L)
        val b = SyncLedger(base.all()); b.localVersion(todo1, c(note = "B"), devB, 1L)
        return SyncLedger(a.all() + b.all())
    }

    // ---------------- B1：改日历 / 写账之前的纯预检 ----------------

    @Test
    fun b1_precheckRejectsOverlongTitleWithInvalidContent() {
        val ledger = SyncLedger(); ledger.localVersion(todo1, c(), devA, 1L)
        val tooLong = c(title = "标".repeat(SyncLimits.MAX_TITLE_CHARS + 1))
        assertEquals(
            "invalid-content",
            LocalWritePrecheck.upsert(true, true, ledger, todo1, tooLong)
        )
        // 预检只读：版本没有多一条
        assertEquals(1, ledger.versionsOf(todo1).size)
        // 同样输入在同步关闭时照旧允许（旧行为不变）
        assertNull(LocalWritePrecheck.upsert(false, true, ledger, todo1, tooLong))
    }

    @Test
    fun b1_precheckRejectsOverlongNoteAndAcceptsValidSameContent() {
        val ledger = SyncLedger(); ledger.localVersion(todo1, c(note = "短"), devA, 1L)
        val longNote = c(note = "注".repeat(SyncLimits.MAX_NOTE_CHARS + 1))
        assertEquals("invalid-content", LocalWritePrecheck.upsert(true, true, ledger, todo1, longNote))
        assertNull(LocalWritePrecheck.upsert(true, true, ledger, todo1, c(note = "短")))
        assertNull(LocalWritePrecheck.upsert(true, true, ledger, todo1, c(note = "改短一点")))
        assertEquals("invalid-content", LocalWritePrecheck.create(true, true, longNote))
        assertNull(LocalWritePrecheck.create(true, true, c(note = "正常")))
        assertNull(LocalWritePrecheck.create(false, true, longNote))
        assertEquals("sync-not-ready", LocalWritePrecheck.upsert(true, false, ledger, todo1, c()))
    }

    @Test
    fun b1_precheckOnConflictBlocksUpdateAndDeleteBeforeCalendar() {
        val ledger = conflictLedger()
        val headsBefore = ledger.headsOf(todo1).map { it.key }.toSet()
        assertEquals("conflict-pending", LocalWritePrecheck.upsert(true, true, ledger, todo1, c(note = "本地编辑")))
        assertEquals(
            "conflict-pending",
            LocalWritePrecheck.delete(true, true, ledger, todo1, c(note = "A"))
        )
        // 只读预检不改账本：两个并发 head 都在，冲突还在
        assertEquals(headsBefore, ledger.headsOf(todo1).map { it.key }.toSet())
        assertTrue(ledger.outcome(todo1).conflict)
    }

    // ---------------- B1：超长旧内容也能删（墓碑清理大字段但合法） ----------------

    @Test
    fun b1_tombstoneOfOverlongOldContentIsValidAndKeepsMatchableMetadata() {
        val old = TodoContent(
            "标".repeat(SyncLimits.MAX_TITLE_CHARS + 300),
            t0, 30,
            "注".repeat(SyncLimits.MAX_NOTE_CHARS + 500),
            "WEEKLY", true
        )
        val tomb = Tombstone.of(old)
        assertNull("超长旧字段构造出的墓碑必须合法", SyncValidate.content(tomb))
        assertEquals(false, tomb.present)
        assertNull(tomb.note)
        assertEquals(SyncLimits.MAX_TITLE_CHARS, tomb.title.length)
        assertEquals(t0, tomb.startMillis)
        assertEquals(30, tomb.durationMinutes)
        assertEquals("WEEKLY", tomb.repeat)
        // 删除预检：没有版本的新账（老库跳过没版本）允许；有正常旧版本的账也允许
        assertNull(LocalWritePrecheck.delete(true, true, SyncLedger(), todo1, old))
        val ledger = SyncLedger(); ledger.localVersion(todo1, c(), devA, 1L)
        assertNull(LocalWritePrecheck.delete(true, true, ledger, todo1, old))
        // 正常长度的墓碑仍保留原字段（exact 匹配用）
        val normal = Tombstone.of(c(title = "数学作业", note = "长备注".repeat(2000)))
        assertEquals("数学作业", normal.title)
        assertEquals(t0, normal.startMillis)
        assertEquals(true, SyncValidate.content(normal) == null)
        // 异常 repeat / start / duration 会被清成合法值
        val weird = Tombstone.of(TodoContent("x", 5, -3, "note", "BOGUS", true))
        assertNull(SyncValidate.content(weird))
        assertEquals(0L, weird.startMillis)
        assertEquals(0, weird.durationMinutes)
        assertEquals("NONE", weird.repeat)
    }

    @Test
    fun b1_tombstoneStillPassesThroughSnapshotCodec() {
        val old = TodoContent("标".repeat(500), t0, 30, "注".repeat(9000), "DAILY", true)
        val ledger = SyncLedger(); ledger.localVersion(todo1, Tombstone.of(old), devA, 1L)
        val back = SyncSnapshot.decode(SyncSnapshot.encode(ledger.all()))
        assertEquals(ledger.all(), back)
        assertEquals(false, back.single().content.present)
        assertNull(back.single().content.note)
    }
}
