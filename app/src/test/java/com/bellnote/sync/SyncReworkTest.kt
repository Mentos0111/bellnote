package com.bellnote.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 审查返工（H1–H3、M6、小项）的回归测试。 */
class SyncReworkTest {
    private val devA = "a".repeat(32)
    private val devB = "b".repeat(32)
    private val todoA = "1".repeat(32)
    private val todoB = "2".repeat(32)
    private val t0 = 1_800_000_000_000L

    private fun c(title: String = "同一门课", start: Long = t0, note: String? = null) =
        TodoContent(title, start, 30, note, "NONE", true).normalized()

    private fun tomb(title: String = "同一门课", start: Long = t0) =
        TodoContent(title, start, 30, "旧备注", "WEEKLY", present = false).normalized()

    private fun activeOf(outcomes: List<TodoOutcome>): Map<String, TodoContent> {
        val out = LinkedHashMap<String, TodoContent>()
        for (o in outcomes) {
            val content = o.content ?: continue
            if (content.present) out[o.todoId] = content
        }
        return out
    }

    // ---------------- H1：三种次序都收敛到同一个规范 todoId ----------------

    @Test
    fun h1_orderAImportsBThenExchangeConverges() {
        val a0 = SyncLedger(); a0.localVersion(todoA, c(), devA, 1L)
        val b0 = SyncLedger(); b0.localVersion(todoB, c(), devB, 1L)

        val p1 = ImportPlanner.plan(a0.all(), listOf(todoA to c()), b0.all(), devA)
        val a1 = p1.mergedVersions
        val aActive = activeOf(p1.outcomes)
        val p2 = ImportPlanner.plan(b0.all(), listOf(todoB to c()), a1, devB)
        val b1 = p2.mergedVersions
        val bActive = activeOf(p2.outcomes)
        val p3 = ImportPlanner.plan(a1, aActive.toList(), b1, devA)
        val a2 = p3.mergedVersions
        val b2 = ImportPlanner.plan(b1, bActive.toList(), a2, devB).mergedVersions

        assertEquals(minOf(todoA, todoB), p3.outcomes.single().todoId)
        assertEquals(a2.map { it.key }.toSet(), b2.map { it.key }.toSet())
        assertEquals(p3.outcomes.map { it.todoId }, p3.outcomes.map { it.todoId }.distinct())
        assertEquals(1, activeOf(p3.outcomes).size)
    }

    @Test
    fun h1_orderBImportsAThenExchangeConverges() {
        val a0 = SyncLedger(); a0.localVersion(todoA, c(), devA, 1L)
        val b0 = SyncLedger(); b0.localVersion(todoB, c(), devB, 1L)

        val p1 = ImportPlanner.plan(b0.all(), listOf(todoB to c()), a0.all(), devB)
        val b1 = p1.mergedVersions
        val bActive = activeOf(p1.outcomes)
        val p2 = ImportPlanner.plan(a0.all(), listOf(todoA to c()), b1, devA)
        val a1 = p2.mergedVersions
        val aActive = activeOf(p2.outcomes)
        val p3 = ImportPlanner.plan(b1, bActive.toList(), a1, devB)
        val b2 = p3.mergedVersions
        val a2 = ImportPlanner.plan(a1, aActive.toList(), b2, devA).mergedVersions

        assertEquals(minOf(todoA, todoB), p3.outcomes.single().todoId)
        assertEquals(a2.map { it.key }.toSet(), b2.map { it.key }.toSet())
        assertEquals(1, activeOf(p3.outcomes).size)
    }

    @Test
    fun h1_tombstoneIsAlsoRelabelledToCanonicalId() {
        val a = SyncLedger(); a.localVersion(todoB, tomb(), devA, 1L)
        val b = SyncLedger(); b.localVersion(todoA, c(), devB, 1L)
        val plan = ImportPlanner.plan(a.all(), emptyList(), b.all(), devA)
        val canonical = minOf(todoA, todoB)
        assertEquals(canonical, plan.outcomes.single().todoId)
        assertTrue(plan.mergedVersions.all { it.todoId == canonical })
        assertTrue(plan.mergedVersions.any { !it.content.present && it.content.title == "同一门课" })
    }

    // ---------------- H2：预览状态摘要 ----------------

    @Test
    fun h2_fingerprintChangesWhenLocalStateChangesAfterPreview() {
        val a = SyncLedger(); a.localVersion(todoA, c(note = "底稿"), devA, 1L)
        val b = SyncLedger(); b.localVersion(todoB, c(note = "对方改"), devB, 1L)
        val p1 = ImportPlanner.plan(a.all(), listOf(todoA to c(note = "底稿")), b.all(), devA)

        // 预览后又来一笔本地修改
        val a2 = SyncLedger(a.all()); a2.localVersion(todoA, c(note = "本机新改"), devA, 2L)
        val p2 = ImportPlanner.plan(a2.all(), listOf(todoA to c(note = "本机新改")), b.all(), devA)

        assertNotEquals(p1.fingerprint, p2.fingerprint)
        // 旧预览里没有新版本；照旧计划整表覆盖就会把它弄丢
        assertTrue(p1.mergedVersions.none { it.key == "$devA:2" })
        assertTrue(p2.mergedVersions.any { it.key == "$devA:2" })
        // 重新预览后的计划：新本地版本还在，并且和对方修改形成冲突（不静默覆盖）
        val outcome = p2.outcomes.single { it.todoId == minOf(todoA, todoB) }
        assertTrue(outcome.conflict)
        assertTrue(p2.diff.conflicts >= 1)
    }

    @Test
    fun h2_fingerprintIsDeterministicForSameState() {
        val a = SyncLedger(); a.localVersion(todoA, c(), devA, 1L)
        val b = SyncLedger(); b.localVersion(todoB, c(note = "B"), devB, 1L)
        val p1 = ImportPlanner.plan(a.all(), listOf(todoA to c()), b.all(), devA)
        val p2 = ImportPlanner.plan(a.all(), listOf(todoA to c()), b.all(), devA)
        assertEquals(p1.fingerprint, p2.fingerprint)
        assertEquals(64, p1.fingerprint.length)
        // 同样版本，换设备号 → 指纹也不同（不同设备不会互相把对方预览当自己的）
        val p3 = ImportPlanner.plan(a.all(), listOf(todoA to c()), b.all(), devB)
        assertNotEquals(p1.fingerprint, p3.fingerprint)
    }

    // ---------------- H3：冲突期本地写政策 ----------------

    private fun conflictLedger(): SyncLedger {
        val base = SyncLedger(); base.localVersion(todoA, c(note = "底稿"), devA, 1L)
        val a = SyncLedger(base.all()); a.localVersion(todoA, c(note = "A"), devA, 2L)
        val b = SyncLedger(base.all()); b.localVersion(todoA, c(note = "B"), devB, 1L)
        return SyncLedger(a.all() + b.all())
    }

    @Test
    fun h3_policyBlocksEditAndDeleteWhileConflictUnresolved() {
        val merged = conflictLedger()
        val headsBefore = merged.headsOf(todoA).map { it.key }.toSet()
        assertEquals(2, headsBefore.size)
        assertTrue(merged.outcome(todoA).conflict)

        assertEquals(
            LocalWritePolicy.Decision.CONFLICT_BLOCKED,
            LocalWritePolicy.decide(merged, todoA, c(note = "本地编辑"))
        )
        assertEquals(
            LocalWritePolicy.Decision.CONFLICT_BLOCKED,
            LocalWritePolicy.decide(merged, todoA, tomb())
        )
        // 决策是只读的：另一个 head 一个都没少，冲突仍在
        assertEquals(headsBefore, merged.headsOf(todoA).map { it.key }.toSet())
        assertTrue(merged.outcome(todoA).conflict)
    }

    @Test
    fun h3_policyStillAllowsNormalEditAndDistinguishesNoop() {
        val ledger = SyncLedger()
        ledger.localVersion(todoA, c(note = "一"), devA, 1L)
        assertEquals(LocalWritePolicy.Decision.WRITE, LocalWritePolicy.decide(ledger, todoA, c(note = "二")))
        assertEquals(LocalWritePolicy.Decision.UNCHANGED, LocalWritePolicy.decide(ledger, todoA, c(note = "一")))
        // 新 todoId 没有版本 → 正常新建
        assertEquals(LocalWritePolicy.Decision.WRITE, LocalWritePolicy.decide(ledger, todoB, c()))
    }

    @Test
    fun h3_afterChoosingAPolicyAllowsWritesAgain() {
        val merged = conflictLedger()
        val chosen = merged.headsOf(todoA).first()
        val seq = merged.versionsOf(todoA).filter { it.deviceId == devA }.maxOf { it.seq } + 1
        merged.resolve(todoA, chosen.key, devA, seq)
        assertFalse(merged.outcome(todoA).conflict)
        assertEquals(
            LocalWritePolicy.Decision.WRITE,
            LocalWritePolicy.decide(merged, todoA, c(note = "选完之后再改"))
        )
    }

    // ---------------- M6：带原字段的墓碑 ----------------

    @Test
    fun m6_localTombstoneAndRemoteOldVersionDoNotResurrect() {
        val a = SyncLedger(); a.localVersion(todoB, tomb(), devA, 1L)
        val b = SyncLedger(); b.localVersion(todoA, c(note = "对方旧版本"), devB, 1L)
        val plan = ImportPlanner.plan(a.all(), emptyList(), b.all(), devA)
        val canonical = minOf(todoA, todoB)
        val outcome = plan.outcomes.single()
        assertEquals(canonical, outcome.todoId)
        assertTrue("首导后必须是冲突待选，不能直接复活", outcome.conflict)
        assertNull("冲突未选之前本机账本不显示它", outcome.content)
        assertTrue(outcome.heads.any { !it.content.present && it.content.title == "同一门课" })
        assertTrue(outcome.heads.any { it.content.present && it.content.note == "对方旧版本" })
        assertEquals(0, activeOf(plan.outcomes).size)
        // 新账本状态里不能出现原 todoId 的复活血
        assertTrue(plan.mergedVersions.all { it.todoId == canonical })
    }

    @Test
    fun m6_tombstoneFieldsSurviveSnapshotRoundTrip() {
        val ledger = SyncLedger(); ledger.localVersion(todoA, tomb(), devA, 1L)
        val back = SyncSnapshot.decode(SyncSnapshot.encode(ledger.all()))
        assertEquals(ledger.all(), back)
        assertFalse(back.single().content.present)
        assertEquals("同一门课", back.single().content.title)
        assertEquals(t0, back.single().content.startMillis)
    }

    @Test
    fun m6_tombstoneWithoutTitleIsNotUsedForMatching() {
        // 老式零值墓碑（没保留原字段）拿不到标题/时间 → 不参与匹配，不能凭模糊相似硬合
        val a = SyncLedger(); a.localVersion(todoA, TodoContent.TOMBSTONE, devA, 1L)
        val b = SyncLedger(); b.localVersion(todoB, c(), devB, 1L)
        val plan = ImportPlanner.plan(a.all(), emptyList(), b.all(), devA)
        assertTrue(plan.rekeys.isEmpty())
        assertEquals(2, plan.outcomes.size)
    }
}
