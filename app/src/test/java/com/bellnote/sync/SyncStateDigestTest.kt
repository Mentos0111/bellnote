package com.bellnote.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

/**
 * B1 回归：两台设备共用「内容状态指纹」。发布字节带发送方 publisher / touch，
 * 但状态摘要必须清掉 publisher 并把 lastSyncAt 归零；否则收到对方快照后摘要永不相等，
 * every sync 都互相回发整包（审查员 B 4 轮探针）。
 */
class SyncStateDigestTest {

    private val devA = "a".repeat(32)
    private val devB = "b".repeat(32)
    private val todo = "1".repeat(32)

    private fun content(note: String) =
        TodoContent("周会", 1_800_000_000_000L, 30, note, "NONE", true).normalized()

    private fun doc() = SpaceDoc(
        name = "空间", ownerDevice = devA, revision = 2L,
        devices = listOf(
            SpaceDevice(devA, "手机A", SyncRole.OWNER),
            SpaceDevice(devB, "平板B", SyncRole.MEMBER)
        ),
        events = mapOf(todo to EventMeta(todo, devA, EventSyncPolicy.ALL_DEVICES, rev = 1L, updatedBy = devA))
    )

    @Test
    fun normalizedDigest_ignoresPublisherAndLastSyncAt() {
        val versions = listOf(SyncVersion(todo, devA, 1L, mapOf(devA to 1L), content("内容")))
        val d1 = doc().copy(
            publisher = devA,
            devices = doc().devices.mapIndexed { i, d -> d.copy(lastSyncAt = 1000L + i) }
        )
        val d2 = doc().copy(publisher = devB)
        assertEquals(SyncStateDigest.of(versions, d1), SyncStateDigest.of(versions, d2))
        assertEquals(SyncStateDigest.ofSnapshot(SyncSnapshot.encode(versions, d1)), SyncStateDigest.of(versions, d2))
    }

    @Test
    fun receiverStateDigest_afterApplyingSenderSnapshot_equalsPublishedNormalizedDigest() {
        val versions = listOf(SyncVersion(todo, devA, 1L, mapOf(devA to 1L), content("A 的内容")))
        val published = SyncSnapshot.encode(
            versions,
            doc().touchLocal(devA, "手机A", 5000L).copy(publisher = devA)
        )
        val incoming = SyncSnapshot.decodeWithDoc(published).second!!
        val mergedB = SpaceDocMerge.merge(
            local = doc().touchLocal(devB, "平板B", 1000L),
            incoming = incoming, sender = devA, localDevice = devB, localName = "平板B", now = 6000L
        )
        val snapDigest = SyncStateDigest.ofSnapshot(published)
        val localDigest = SyncStateDigest.of(versions, mergedB)
        assertEquals("收到即相等，不能触发 needBackfill 回发", snapDigest, localDigest)
    }

    @Test
    fun tracker_afterApplyingEqualNormalizedSnapshot_doesNotNeedBackfillOrPublish() {
        val versions = listOf(SyncVersion(todo, devA, 1L, mapOf(devA to 1L), content("A 的内容")))
        val d = SyncStateDigest.of(versions, doc())
        val tracker = RemoteSyncTracker()
        tracker.onPublished(d, "1".repeat(32), 1000L)
        tracker.onIncomingApplied(d, d)
        assertFalse(tracker.shouldPublish(d, 2000L))
        assertFalse("needBackfill 不能因同内容快照变 true", tracker.backfillPending())
    }
}
