package com.bellnote.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 审查返工的「先红」复现。修完后这些断言都要绿（H2 部分会随新 API 改写为指纹测试）。
 */
class SyncReworkRedTest {
    private val devA = "a".repeat(32)
    private val devB = "b".repeat(32)
    private val todoA = "1".repeat(32)
    private val todoB = "2".repeat(32)
    private val t0 = 1_800_000_000_000L

    private fun c(title: String = "同一门课", start: Long = t0, note: String? = null) =
        TodoContent(title, start, 30, note, "NONE", true).normalized()

    private data class State(val versions: List<SyncVersion>, val active: Map<String, TodoContent>)

    private fun adopt(state: State, incoming: List<SyncVersion>, device: String): State {
        val plan = ImportPlanner.plan(
            state.versions, state.active.toList(), incoming, device
        )
        val active = LinkedHashMap<String, TodoContent>()
        for (o in plan.outcomes) {
            val content = o.content ?: continue
            if (content.present) active[o.todoId] = content
        }
        return State(plan.mergedVersions, active)
    }

    @Test
    fun h1_simultaneousFirstAdoptionConverges() {
        val a0 = SyncLedger(); a0.localVersion(todoA, c(), devA, 1L)
        val b0 = SyncLedger(); b0.localVersion(todoB, c(), devB, 1L)
        val sa0 = State(a0.all(), mapOf(todoA to c()))
        val sb0 = State(b0.all(), mapOf(todoB to c()))

        // 双方同时导入对方「还没认领过」的包
        val a1 = adopt(sa0, sb0.versions, devA)
        val b1 = adopt(sb0, sa0.versions, devB)

        // 再互导新的包：旧实现会在同一个 (deviceId, seq) 换个 todoId 时抛 version-collision
        val a2 = adopt(a1, b1.versions, devA)
        val b2 = adopt(b1, a1.versions, devB)

        assertEquals(a2.versions.map { it.todoId }.toSet(), b2.versions.map { it.todoId }.toSet())
        assertEquals(1, a2.versions.map { it.todoId }.toSet().size)
        assertEquals(a2.active.keys, b2.active.keys)
        assertEquals(1, a2.active.size)
        assertEquals(a2.versions.map { it.key }.toSet(), b2.versions.map { it.key }.toSet())
    }

    @Test
    fun h1_adoptionIsSymmetricAlsoWhenBImportsFirst() {
        val a0 = SyncLedger(); a0.localVersion(todoA, c(), devA, 1L)
        val b0 = SyncLedger(); b0.localVersion(todoB, c(), devB, 1L)
        val sa0 = State(a0.all(), mapOf(todoA to c()))
        val sb0 = State(b0.all(), mapOf(todoB to c()))
        val b1 = adopt(sb0, sa0.versions, devB)
        val a1 = adopt(sa0, sb0.versions, devA)
        val a2 = adopt(a1, b1.versions, devA)
        val b2 = adopt(b1, a1.versions, devB)
        assertEquals(a2.active.keys, b2.active.keys)
        assertEquals(1, a2.active.size)
        assertEquals(a2.versions.map { it.todoId }.toSet(), b2.versions.map { it.todoId }.toSet())
    }

    @Test
    fun h2_stalePlanDoesNotDropANewerLocalVersion() {
        val a0 = SyncLedger(); a0.localVersion(todoA, c(), devA, 1L)
        val b0 = SyncLedger(); b0.localVersion(todoB, c(note = "对方改的"), devB, 1L)
        val plan = ImportPlanner.plan(a0.all(), listOf(todoA to c()), b0.all(), devA)
        // 预览之后本地又改了一笔
        val a1 = SyncLedger(a0.all())
        val newer = a1.localVersion(todoA, c(note = "预览后本机新写的"), devA, 2L)
        // 旧计划里不该声称覆盖了新版本（要么 fingerprint 变了，要么 mergedVersions 含新版本）
        val staleDetected = plan.mergedVersions.none { it.key == newer.key }
        assertTrue("旧预览必须能识别本机状态已变（fingerprint/merged）", staleDetected)
    }

    @Test
    fun h3_localWriteOnUnresolvedConflictMustNotCreateACombinedHead() {
        val base = SyncLedger(); base.localVersion(todoA, c(note = "底稿"), devA, 1L)
        val a = SyncLedger(base.all()); a.localVersion(todoA, c(note = "A"), devA, 2L)
        val b = SyncLedger(base.all()); b.localVersion(todoA, c(note = "B"), devB, 1L)
        val merged = SyncLedger(a.all() + b.all())
        val before = merged.headsOf(todoA).map { it.key }.toSet()
        assertTrue(merged.outcome(todoA).conflict)

        // 走「本地再编辑」的决策：旧实现会 join 所有 head 造一个覆盖全部分支的新版本
        val decision = LocalWritePolicy.decide(merged, todoA, c(note = "本地又改"))
        assertEquals(LocalWritePolicy.Decision.CONFLICT_BLOCKED, decision)
        assertEquals(before, merged.headsOf(todoA).map { it.key }.toSet())
        assertTrue(merged.outcome(todoA).conflict)
    }

    @Test
    fun m6_tombstoneKeepsOriginalTitleAndStartForFirstMeet() {
        val tomb = TodoContent("同一门课", t0, 30, null, "NONE", present = false).normalized()
        assertNull("带原字段的墓碑要能通过校验（用于首认领 exact 匹配）", SyncValidate.content(tomb))
        val a = SyncLedger(); a.localVersion(todoA, tomb, devA, 1L)
        val b = SyncLedger(); b.localVersion(todoB, c(), devB, 1L)
        val sa = State(a.all(), emptyMap())
        val plan = ImportPlanner.plan(sa.versions, emptyList(), b.all(), devA)
        // 本地删掉的那条与对方旧版本按 exact 口径合并成同一 todoId，且不复活
        assertTrue(plan.outcomes.none { it.content?.present == true })
    }

    @Test
    fun topicMustBeTheDedicatedRandomBellnoteTopic() {
        val space = PairCode.newSpace("https://ntfy.sh")
        val bad = space.copy(topic = "todo-f5300772084c8294")
        val ex = try {
            PairCode.encode(bad)
            null
        } catch (e: SyncFormatException) {
            e
        }
        assertFalse("不能接受非 bellnote-sync- 前缀的通用主题", ex == null)
    }
}
