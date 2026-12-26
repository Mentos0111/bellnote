package com.bellnote.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** B2 / D3 回归：对端 resolve 选「活版本」后，本机删除标记与缺失原件要有唯一的解禁口径。 */
class SyncResolvedLiveTest {

    private val a = "a".repeat(32)
    private val b = "b".repeat(32)
    private val todo = "1".repeat(32)
    private val start = 1_800_000_000_000L

    private fun content(note: String) =
        TodoContent("周会", start, 30, note, "NONE", true).normalized()

    private val base = SyncVersion(todo, a, 1L, mapOf(a to 1L), content("共同底稿"))
    private val tomb = SyncVersion(todo, a, 2L, mapOf(a to 2L), TodoContent.TOMBSTONE)
    private val edit = SyncVersion(todo, b, 1L, mapOf(a to 1L, b to 1L), content("B 的修改"))

    @Test
    fun unresolvedConflict_andOldLiveEcho_doNotUnlockDeletedForever() {
        val ledger = SyncLedger(listOf(base, tomb, edit))
        val before = ledger.outcome(todo)
        assertTrue(before.conflict)
        assertFalse(SyncAccessRules.resolvedLiveReplacesLocalTombstone(before, a, ledger.all()))

        // 只来了普通旧活版本、没有覆盖本机墓碑：也不解锁。
        val conflictWithOldLive = SyncLedger(listOf(base, tomb, edit))
        assertFalse(
            SyncAccessRules.resolvedLiveReplacesLocalTombstone(
                conflictWithOldLive.outcome(todo), a, conflictWithOldLive.all()
            )
        )
    }

    @Test
    fun remoteResolveToLive_unlocksDeleter_onlyWhenResolvedVersionCoversItsTombstone() {
        val ledger = SyncLedger(listOf(base, tomb, edit))
        ledger.resolve(todo, edit.key, b, 2L)
        val after = ledger.outcome(todo)
        assertFalse(after.conflict)
        assertEquals("B 的修改", after.content?.note)
        assertTrue(SyncAccessRules.resolvedLiveReplacesLocalTombstone(after, a, ledger.all()))
        // 对端自己没有墓碑，不该被这个条件影响。
        assertFalse(SyncAccessRules.resolvedLiveReplacesLocalTombstone(after, b, ledger.all()))
    }

    @Test
    fun resolveToDelete_doesNotUnlockLive() {
        val ledger = SyncLedger(listOf(base, tomb, edit))
        ledger.resolve(todo, tomb.key, b, 2L)
        val after = ledger.outcome(todo)
        assertFalse(after.conflict)
        assertFalse(after.content?.present == true)
        assertFalse(SyncAccessRules.resolvedLiveReplacesLocalTombstone(after, a, ledger.all()))
    }

    @Test
    fun calendarApplyPolicy_restoresOriginalOnlyWhenResolvedLiveOverridesLocalTombstone() {
        val ordinaryMissing = CalendarApplyPolicy.decide(
            conflict = false, desiredPresent = true, rowOwnerLocal = true, desiredReadOnly = false,
            lookupAvailable = true, existingLocal = false, localValid = true
        )
        assertEquals("旧的普通缺失仍走 SKIP_MISSING", CalendarApplyPolicy.Action.SKIP_MISSING, ordinaryMissing)
        val resolvedLiveMissing = CalendarApplyPolicy.decide(
            conflict = false, desiredPresent = true, rowOwnerLocal = true, desiredReadOnly = false,
            lookupAvailable = true, existingLocal = false, localValid = true,
            resolvedLiveReplacesLocalTombstone = true
        )
        assertEquals(
            "对端 resolve 活版本覆盖本机墓碑时，缺失原件走 RESTORE_ORIGINAL",
            CalendarApplyPolicy.Action.RESTORE_ORIGINAL, resolvedLiveMissing
        )
        // 只读/非本机原件不走重建。
        assertEquals(
            CalendarApplyPolicy.Action.SKIP_READONLY,
            CalendarApplyPolicy.decide(false, true, true, true, true, false, true, true)
        )
        assertEquals(
            CalendarApplyPolicy.Action.APPLY_MIRROR,
            CalendarApplyPolicy.decide(false, true, false, false, true, false, true, true)
        )
    }
}
