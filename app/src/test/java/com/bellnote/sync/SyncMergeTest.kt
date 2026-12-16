package com.bellnote.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 合并数学 / 双副本收敛 / 导入预览计数 —— 纯 JVM，不用真的联网或设备。
 */
class SyncMergeTest {

    private val devA = "a".repeat(32)
    private val devB = "b".repeat(32)
    private val devC = "c".repeat(32)
    private val todo1 = "1".repeat(32)
    private val todo2 = "2".repeat(32)
    private val todo3 = "3".repeat(32)
    private val todo4 = "4".repeat(32)
    private val todo5 = "5".repeat(32)
    private val t0 = 1_800_000_000_000L
    private val t1 = t0 + 3_600_000L
    private val t2 = t0 + 7_200_000L
    private val t3 = t0 + 10_800_000L
    private val t4 = t0 + 14_400_000L

    private fun content(
        title: String,
        start: Long,
        duration: Int = 30,
        note: String? = null,
        repeat: String = "NONE"
    ): TodoContent = TodoContent(title, start, duration, note, repeat, true).normalized()

    /** 测试用的一个副本：只会生成自己设备的版本（序号单调）。 */
    private class Replica(val deviceId: String, initial: Collection<SyncVersion> = emptyList()) {
        var ledger = SyncLedger(initial)
        private var seq = initial.filter { it.deviceId == deviceId }.maxOfOrNull { it.seq } ?: 0L

        private fun next(): Long = ++seq

        fun write(todoId: String, c: TodoContent): SyncVersion =
            ledger.localVersion(todoId, c, deviceId, next())

        fun delete(todoId: String): SyncVersion =
            ledger.localVersion(todoId, TodoContent.TOMBSTONE, deviceId, next())

        fun merge(other: Collection<SyncVersion>) {
            ledger = ledger.merged(other)
        }
    }

    @Test
    fun everyMergeOrderConvergesToTheSameLedger() {
        val a = Replica(devA)
        a.write(todo1, content("周会", t0, 30, "旧备注", "NONE"))
        a.write(todo2, content("买牛奶", t1, 15))
        a.write(todo1, content("周会", t2, 45, "改了备注", "WEEKLY"))
        a.delete(todo2)
        a.write(todo3, content("交作业", t3, 60))

        val b = Replica(devB)
        b.write(todo4, content("打电话", t4, 10))
        b.write(todo4, content("打电话", t4 + 600_000, 20, "回电", "DAILY"))

        val pkgA = a.ledger.all()
        val pkgB = b.ledger.all()

        // A→B 和 B→A：同样的两份数据、不同的接收顺序
        val ab = SyncLedger(pkgA + pkgB)
        val ba = SyncLedger(pkgB + pkgA)
        assertEquals(ab.all(), ba.all())
        assertEquals(ab.outcomes(), ba.outcomes())

        // 同一包重复：第二次什么都不新增
        val inc = SyncLedger(pkgA)
        assertTrue(inc.addAll(pkgB) > 0)
        assertEquals(0, inc.addAll(pkgB))
        assertEquals(ab.all(), inc.all())

        // 结果：新增/改时间/改备注/改重复/删除都对
        val view = ab.outcomes().associate { it.todoId to it.content }
        assertEquals(content("周会", t2, 45, "改了备注", "WEEKLY"), view[todo1])
        assertNull(view[todo2])
        assertEquals(content("交作业", t3, 60), view[todo3])
        assertEquals(content("打电话", t4 + 600_000, 20, "回电", "DAILY"), view[todo4])
        assertEquals(3, view.count { it.value != null })
        assertEquals(4, ab.todoIds().size)
        assertEquals(0, ab.conflicts().size)
    }

    @Test
    fun oldVersionCannotOverrideNewerOrResurrectDeleted() {
        val a = Replica(devA)
        val v1 = a.write(todo1, content("原始标题", t0, 30, "第一版"))
        val oldPkg = a.ledger.all()
        val v2 = a.write(todo1, content("原始标题", t0, 30, "第二版"))
        assertEquals(2, v2.seq)

        // 重放旧版本：不能把备注改回第一版
        val replayOld = SyncLedger(a.ledger.all())
        assertEquals(0, replayOld.addAll(oldPkg))
        assertEquals("第二版", replayOld.outcome(todo1).content?.note)
        assertEquals(0, replayOld.conflicts().size)
        assertEquals(1, replayOld.headsOf(todo1).size)
        assertNotEquals(v1.key, replayOld.headsOf(todo1)[0].key)

        // 删除后再重放更早的版本：不能复活
        a.delete(todo1)
        val afterDelete = SyncLedger(a.ledger.all())
        assertNull(afterDelete.outcome(todo1).content)
        assertEquals(0, afterDelete.addAll(oldPkg))
        assertEquals(0, afterDelete.addAll(listOf(v2)))
        assertNull(afterDelete.outcome(todo1).content)
        assertEquals(0, afterDelete.conflicts().size)
        assertTrue(afterDelete.outcome(todo1).heads.all { !it.content.present })
    }

    @Test
    fun concurrentEditsKeepBothBranchesAndNeitherWinsBeforeChoice() {
        val a = Replica(devA)
        a.write(todo1, content("体检", t0, 30, "共同底稿"))
        val b = Replica(devB, a.ledger.all())

        b.write(todo1, content("体检", t0, 30, "B 的备注"))
        a.write(todo1, content("体检", t0, 30, "A 的备注"))

        val onA = SyncLedger(a.ledger.all() + b.ledger.all())
        val onB = SyncLedger(b.ledger.all() + a.ledger.all())
        assertEquals(onA.outcomes(), onB.outcomes())

        val outcome = onA.outcome(todo1)
        assertTrue(outcome.conflict)
        assertEquals(2, outcome.heads.size)
        // 未选之前：本机账本停在共同祖先（不是任何一方的猜测）
        assertEquals("共同底稿", outcome.content?.note)
        assertEquals(setOf("A 的备注", "B 的备注"), outcome.heads.map { it.content.note }.toSet())

        // 在 A 上选定 B 的分支 → 生成覆盖所有旧分支的新版本
        val chosen = outcome.heads.first { it.content.note == "B 的备注" }
        val seq = onA.versionsOf(todo1).filter { it.deviceId == devA }.maxOf { it.seq } + 1
        val resolved = onA.resolve(todo1, chosen.key, devA, seq)
        assertTrue(resolved.vector[devA]!! >= 2)
        assertTrue(resolved.vector[devB]!! >= 1)
        val resolvedOutcome = onA.outcome(todo1)
        assertFalse(resolvedOutcome.conflict)
        assertEquals("B 的备注", resolvedOutcome.content?.note)
        assertEquals(1, resolvedOutcome.heads.size)

        // 另一侧收到选定的新版本后再合并：稳定收敛到同一个结果
        val bAfter = onB.merged(listOf(resolved))
        assertFalse(bAfter.outcome(todo1).conflict)
        assertEquals("B 的备注", bAfter.outcome(todo1).content?.note)
        val aAgain = onA.merged(bAfter.all())
        assertEquals(aAgain.outcomes(), bAfter.outcomes())
    }

    @Test
    fun deleteVersusEditIsAConflictAndChoosingDeleteConverges() {
        val a = Replica(devA)
        a.write(todo1, content("交水费", t0, 30, "底稿"))
        val b = Replica(devB, a.ledger.all())

        b.write(todo1, content("交水费", t0, 30, "B 改了备注"))
        a.delete(todo1)

        val onA = SyncLedger(a.ledger.all() + b.ledger.all())
        val onB = SyncLedger(b.ledger.all() + a.ledger.all())
        val outcome = onA.outcome(todo1)
        assertTrue(outcome.conflict)
        assertEquals(2, outcome.heads.size)
        assertTrue(outcome.heads.any { !it.content.present })
        assertTrue(outcome.heads.any { it.content.present })
        // 未选之前回到共同底稿（而不是猜「删」或「留」）
        assertEquals("底稿", outcome.content?.note)
        assertEquals(onA.outcomes(), onB.outcomes())

        val tombstone = outcome.heads.first { !it.content.present }
        val resolved = onA.resolve(todo1, tombstone.key, devA, 4)
        assertNull(onA.outcome(todo1).content)
        assertFalse(onA.outcome(todo1).conflict)

        val bAfter = onB.merged(listOf(resolved))
        assertNull(bAfter.outcome(todo1).content)
        assertFalse(bAfter.outcome(todo1).conflict)
        // 再合并 / 重复合并都稳定
        assertEquals(bAfter.outcomes(), onA.merged(bAfter.all()).outcomes())
        assertEquals(bAfter.all(), onA.merged(bAfter.all()).all())
    }

    @Test
    fun independentCreationsOfSameIdAreConcurrentWithNoBaseSoLedgerStaysEmptyUntilChosen() {
        val a = Replica(devA)
        a.write(todo1, content("版本 A", t0))
        val b = Replica(devB)
        b.write(todo1, content("版本 B", t1))

        val merged = SyncLedger(a.ledger.all() + b.ledger.all())
        val outcome = merged.outcome(todo1)
        assertTrue(outcome.conflict)
        assertNull(outcome.base)
        assertNull(outcome.content)
        assertEquals(2, outcome.heads.size)
        assertEquals(0, merged.headsOf(todo1).count { !it.content.present })
    }

    @Test
    fun identicalConcurrentContentIsNotAConflict() {
        val a = Replica(devA)
        a.write(todo1, content("跑步", t0, 30, "5 公里"))
        val b = Replica(devB, a.ledger.all())
        b.write(todo1, content("跑步", t0, 30, "5 公里"))
        a.write(todo1, content("跑步", t0, 30, "5 公里"))

        val merged = SyncLedger(a.ledger.all() + b.ledger.all())
        val outcome = merged.outcome(todo1)
        assertFalse(outcome.conflict)
        assertEquals("5 公里", outcome.content?.note)
        assertEquals(2, outcome.heads.size)
        assertTrue(merged.conflicts().isEmpty())
    }

    @Test
    fun threeWayConflictKeepsAllThreeAndResolvesByAnyChoice() {
        val base = Replica(devA)
        base.write(todo1, content("三岔口", t0, 30, "底稿"))
        val a = Replica(devA, base.ledger.all())
        val b = Replica(devB, base.ledger.all())
        val c = Replica(devC, base.ledger.all())

        a.write(todo1, content("三岔口", t0, 30, "A"))
        b.write(todo1, content("三岔口", t0, 30, "B"))
        c.write(todo1, content("三岔口", t0, 30, "C"))

        val merged = SyncLedger(a.ledger.all() + b.ledger.all() + c.ledger.all())
        val outcome = merged.outcome(todo1)
        assertTrue(outcome.conflict)
        assertEquals(3, outcome.heads.size)
        assertEquals("底稿", outcome.content?.note)
        assertEquals(setOf("A", "B", "C"), outcome.heads.map { it.content.note }.toSet())

        val chosen = outcome.heads.first { it.content.note == "C" }
        val resolved = merged.resolve(todo1, chosen.key, devB, 9)
        assertFalse(merged.outcome(todo1).conflict)
        assertEquals("C", merged.outcome(todo1).content?.note)
        assertTrue(VersionMath.covers(resolved.vector, outcome.heads[0].vector))
        assertTrue(VersionMath.covers(resolved.vector, outcome.heads[1].vector))
        assertTrue(VersionMath.covers(resolved.vector, outcome.heads[2].vector))
    }

    @Test
    fun importPreviewCountsMatchApplyingTheMergedOutcomes() {
        val a = Replica(devA)
        a.write(todo1, content("周会", t0, 30, "旧"))
        a.write(todo2, content("买牛奶", t1, 15))
        a.write(todo3, content("存钱", t2, 60))
        val b = Replica(devB, a.ledger.all())

        b.write(todo1, content("周会", t0, 30, "新"))
        b.delete(todo2)
        b.write(todo4, content("锻炼", t3, 45, "带水"))

        val localActive = a.ledger.outcomes().mapNotNull { o -> o.content?.let { o.todoId to it } }
        val plan = ImportPlanner.plan(a.ledger.all(), localActive, b.ledger.all(), devA)
        assertEquals(ImportDiff(1, 1, 1, 0, emptyList()), plan.diff)
        assertTrue(plan.rekeys.isEmpty())

        // 合并后的视图与预览同一份结果
        val afterActive = plan.outcomes.mapNotNull { o -> o.content?.let { o.todoId to it } }
        assertEquals(3, afterActive.size)
        assertEquals("新", plan.outcomes.first { it.todoId == todo1 }.content?.note)
        assertNull(plan.outcomes.first { it.todoId == todo2 }.content)
        assertEquals("带水", plan.outcomes.first { it.todoId == todo4 }.content?.note)

        // 同一包再导一次：全部为 0，版本数不涨（不重复新增）
        val plan2 = ImportPlanner.plan(plan.mergedVersions, afterActive, b.ledger.all(), devA)
        assertEquals(ImportDiff(0, 0, 0, 0, emptyList()), plan2.diff)
        assertEquals(plan.mergedVersions.size, plan2.mergedVersions.size)
        assertEquals(plan.mergedVersions, plan2.mergedVersions)

        // 导入后拿旧包（A 的旧状态）重放：不会把新状态盖回去
        val plan3 = ImportPlanner.plan(plan2.mergedVersions, afterActive, a.ledger.all(), devA)
        assertEquals(ImportDiff(0, 0, 0, 0, emptyList()), plan3.diff)
        assertEquals(plan.mergedVersions, plan3.mergedVersions)
    }

    @Test
    fun adoptionMatchesOnlyByExactTitleAndStartTime() {
        val a = Replica(devA)
        a.write(todo1, content("数学作业", t0, 60, "同一份"))
        val b = Replica(devB)
        b.write(todo2, content("数学作业", t0, 60, "同一份"))

        val localActive = a.ledger.outcomes().mapNotNull { o -> o.content?.let { o.todoId to it } }
        val plan = ImportPlanner.plan(a.ledger.all(), localActive, b.ledger.all(), devA)
        // H1 返工：规范 todoId = min(本机 id, 对方 id)，与谁先导入无关（这里 todo1 < todo2）。
        val canonical = minOf(todo1, todo2)
        assertEquals(canonical, plan.outcomes.single().todoId)
        assertEquals(ImportDiff(0, 0, 0, 0, emptyList()), plan.diff)
        assertEquals(1, plan.outcomes.size)
        assertFalse(plan.outcomes[0].conflict)
        assertEquals("同一份", plan.outcomes[0].content?.note)
    }

    @Test
    fun adoptionRekeysLocalTodoToSmallerRemoteCanonicalId() {
        // 本机 todo2 > 对方 todo1：两边都要落到 canonical=todo1
        val a = Replica(devA)
        a.write(todo2, content("取快递", t0, 10))
        val b = Replica(devB)
        b.write(todo1, content("取快递", t0, 10))
        val localActive = a.ledger.outcomes().mapNotNull { o -> o.content?.let { o.todoId to it } }
        val plan = ImportPlanner.plan(a.ledger.all(), localActive, b.ledger.all(), devA)
        assertEquals(todo1, plan.outcomes.single().todoId)
        assertEquals(mapOf(todo2 to todo1), plan.rekeys)
        assertEquals(todo1, plan.relabels[todo2])
        assertTrue(plan.mergedVersions.all { it.todoId == todo1 })
        // 对方视角算出来也必须是同一个 canonical
        val planB = ImportPlanner.plan(b.ledger.all(), b.ledger.outcomes().mapNotNull { o -> o.content?.let { o.todoId to it } }, a.ledger.all(), devB)
        assertEquals(todo1, planB.outcomes.single().todoId)
        assertTrue(planB.relabels[todo2] == todo1 || planB.relabels.isEmpty())
    }

    @Test
    fun adoptionWithDifferentOtherFieldsBecomesConflictNotSilentOverwrite() {
        val a = Replica(devA)
        a.write(todo1, content("数学作业", t0, 60, "A 的备注"))
        val b = Replica(devB)
        b.write(todo2, content("数学作业", t0, 45, "B 的备注"))

        val localActive = a.ledger.outcomes().mapNotNull { o -> o.content?.let { o.todoId to it } }
        val plan = ImportPlanner.plan(a.ledger.all(), localActive, b.ledger.all(), devA)
        val canonical = minOf(todo1, todo2)
        assertEquals(1, plan.diff.conflicts)
        assertEquals(listOf(canonical), plan.diff.conflictIds)
        val outcome = plan.outcomes.first { it.todoId == canonical }
        assertTrue(outcome.conflict)
        assertEquals(2, outcome.heads.size)
        assertNull(outcome.base)
        assertEquals(setOf("A 的备注", "B 的备注"), outcome.heads.map { it.content.note }.toSet())
        // 预览里那一行确实会被材料化成「不在账本里」（冲突未选前不猜）
        assertEquals(1, plan.diff.deleted)
        assertEquals(0, plan.diff.added)
    }

    @Test
    fun nearMatchesAreNotAdopted() {
        val a = Replica(devA)
        a.write(todo1, content("数学作业", t0, 60))
        val b = Replica(devB)
        b.write(todo2, content("数学 作业", t0, 60)) // 中间多一个空格 = 不是同一串标题
        b.write(todo3, content("数学作业", t1, 60)) // 开始时间不同
        val localActive = a.ledger.outcomes().mapNotNull { o -> o.content?.let { o.todoId to it } }
        val plan = ImportPlanner.plan(a.ledger.all(), localActive, b.ledger.all(), devA)
        assertTrue(plan.rekeys.isEmpty())
        assertEquals(3, plan.outcomes.size)
        assertEquals(2, plan.diff.added)
        assertEquals(0, plan.diff.conflicts)
    }

    @Test
    fun adoptionIsSkippedWhenMoreThanOneRemoteCandidateMatches() {
        val a = Replica(devA)
        a.write(todo1, content("取快递", t0, 10))
        val b = Replica(devB)
        b.write(todo2, content("取快递", t0, 10))
        b.write(todo3, content("取快递", t0, 10, "另一个版本"))
        val localActive = a.ledger.outcomes().mapNotNull { o -> o.content?.let { o.todoId to it } }
        val plan = ImportPlanner.plan(a.ledger.all(), localActive, b.ledger.all(), devA)
        assertTrue(plan.rekeys.isEmpty())
        assertFalse(plan.outcomes.first { it.todoId == todo1 }.conflict)
        assertEquals(3, plan.outcomes.size)
    }

    @Test
    fun ledgerRejectsSameDeviceSeqWithDifferentPayload() {
        val a = Replica(devA)
        val v1 = a.write(todo1, content("A", t0))
        val forged = v1.copy(content = content("被改过的同序号", t0))
        val ex = try {
            SyncLedger(listOf(v1, forged))
            null
        } catch (e: SyncFormatException) {
            e
        }
        assertEquals("version-collision", ex?.code)
    }

    @Test
    fun vectorCoverageIsComponentWiseAndIgnoresClock() {
        val small = mapOf(devA to 1L, devB to 1L)
        val big = mapOf(devA to 2L, devB to 1L)
        val other = mapOf(devA to 1L, devB to 2L)
        assertTrue(VersionMath.covers(big, small))
        assertFalse(VersionMath.covers(small, big))
        assertFalse(VersionMath.covers(big, other))
        assertFalse(VersionMath.covers(other, big))
        // 两条版本内容时间戳谁新谁旧都一样：只看向量，不看手机时钟
        val a1 = SyncVersion(todo1, devA, 1, small, content("X", t0))
        val a2 = SyncVersion(todo1, devB, 2, big, content("X", t0 + 999_999_999))
        assertTrue(VersionMath.supersedes(a2, a1))
        assertFalse(VersionMath.supersedes(a1, a2))
    }
}
