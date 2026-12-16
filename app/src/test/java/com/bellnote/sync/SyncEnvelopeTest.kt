package com.bellnote.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 联网中转协议：分片封套、组装、NDJSON 解析、状态机（纯 JVM）。 */
class SyncEnvelopeTest {

    private fun bytes(n: Int): ByteArray = ByteArray(n) { ((it * 37 + 11) and 0xFF).toByte() }

    private fun assertBodyUnder4K(lines: List<String>) {
        for (line in lines) {
            val size = line.toByteArray(Charsets.UTF_8).size
            assertTrue("body bytes=$size 必须 <4KB", size < 4096)
            assertTrue("body bytes=$size 必须 <= MAX_HTTP_BODY_BYTES", size <= SyncEnvelope.MAX_HTTP_BODY_BYTES)
        }
    }

    @Test
    fun packAndReassembleRoundTripsAndEachBodyIsUnder4K() {
        val pkg = bytes(5000)
        val sid = SyncIds.newId()
        val lines = SyncEnvelope.pack(pkg, sid)
        assertTrue("5000 字节密文应切成多片", lines.size > 1)
        assertBodyUnder4K(lines)
        val g = SyncEnvelopeGrouper()
        var completed: List<Pair<String, ByteArray>> = emptyList()
        for (l in lines) {
            g.offer(l)
            completed = g.completedSnapshots()
        }
        assertEquals(1, completed.size)
        assertEquals(sid, completed[0].first)
        assertTrue(pkg.contentEquals(completed[0].second))
        // 每片都能被 parse 回同样的 snapshotId / 总片数
        for ((i, l) in lines.withIndex()) {
            val c = SyncEnvelope.parse(l)
            assertNotNull(c)
            assertEquals(sid, c!!.snapshotId)
            assertEquals(i, c.index)
            assertEquals(lines.size, c.total)
            assertEquals(1, SyncEnvelope.parse(l)!!.let { if (it.payload.isNotEmpty()) 1 else 0 })
        }
    }

    @Test
    fun boundaryOneByteAndMaxNetworkPackage() {
        val small = bytes(1)
        val sid = SyncIds.newId()
        val l1 = SyncEnvelope.pack(small, sid)
        assertEquals(1, l1.size)
        assertBodyUnder4K(l1)
        val g1 = SyncEnvelopeGrouper(); g1.offer(l1[0])
        assertTrue(small.contentEquals(g1.completedSnapshots().single().second))

        // 恰好在联网上限：仍可发，片数在 MAX_NET_CHUNKS 内，每片 <4KB
        val max = bytes(SyncEnvelope.MAX_NET_PACKAGE_BYTES)
        val l2 = SyncEnvelope.pack(max, SyncIds.newId())
        assertTrue(l2.size <= SyncEnvelope.MAX_NET_CHUNKS)
        assertBodyUnder4K(l2)
        val g2 = SyncEnvelopeGrouper()
        for (l in l2) g2.offer(l)
        assertTrue(max.contentEquals(g2.completedSnapshots().single().second))

        // 超过联网上限：在发第一片前就报错（抛异常，无片可发）
        val ex = try {
            SyncEnvelope.pack(bytes(SyncEnvelope.MAX_NET_PACKAGE_BYTES + 1), SyncIds.newId())
            null
        } catch (e: SyncFormatException) {
            e
        }
        assertEquals("too-large-network", ex?.code)
    }

    @Test
    fun outOfOrderAndDuplicateChunksStillAssemble() {
        val pkg = bytes(9000)
        val lines = SyncEnvelope.pack(pkg, SyncIds.newId())
        val g = SyncEnvelopeGrouper()
        // 倒序 + 每片重复两次
        for (l in lines.reversed()) {
            g.offer(l)
            g.offer(l)
        }
        assertEquals(1, g.completedSnapshots().size)
        assertTrue(pkg.contentEquals(g.completedSnapshots()[0].second))
        // 已完成的快照再来（重复取回）也不会重复交出
        g.offer(lines[0])
        assertEquals(1, g.completedSnapshots().size)
    }

    @Test
    fun completedGroupsDoNotConsumeLimitAndManySnapshotsInOneFetchAllComplete() {
        val g = SyncEnvelopeGrouper(maxGroups = 2)
        for (i in 0 until 100) {
            val pkg = bytes(20 + i)
            val sid = i.toString(16).padStart(32, '0')
            g.offer(SyncEnvelope.pack(pkg, sid).single(), 1000L + i)
        }
        // 旧实现完成组不释放名额：第 3 份起就被丢；现在 100 份全在。
        assertEquals(100, g.completedSnapshots().size)
        assertNull(g.pendingMinTimeSeconds())
    }

    @Test
    fun pendingChunksExposeEarliestTimeSoCursorCanBackOffAndCompleteNextFetch() {
        val pkg = bytes(12_000)
        val lines = SyncEnvelope.pack(pkg, SyncIds.newId())
        assertTrue(lines.size >= 2)
        val g = SyncEnvelopeGrouper()
        // 第一轮只看到前几片，服务器时间 2000..2020：游标最多只能推进到 2000，不能越过
        for (i in 0 until lines.size - 1) g.offer(lines[i], 2000L + i * 10L)
        assertTrue(g.completedSnapshots().isEmpty())
        assertEquals(2000L, g.pendingMinTimeSeconds())
        // 下一轮 since=2000-120 会重叠拉回这些片，再收到最后一片即可凑齐
        for (i in 0 until lines.size - 1) g.offer(lines[i], 2000L + i * 10L)
        g.offer(lines.last(), 2500L)
        assertEquals(1, g.completedSnapshots().size)
        assertTrue(pkg.contentEquals(g.completedSnapshots().single().second))
        assertNull(g.pendingMinTimeSeconds())
    }

    @Test
    fun abandonedPartialGroupIsDroppedByAgeSoCursorDoesNotStickForever() {
        val pkg = bytes(9000)
        val lines = SyncEnvelope.pack(pkg, SyncIds.newId())
        val g = SyncEnvelopeGrouper()
        g.offer(lines[0], 1_000L) // 一个永远缺片的旧半包
        assertEquals(1_000L, g.pendingMinTimeSeconds())
        assertEquals(1, g.dropPendingOlderThan(1_000L + SyncEnvelopeGrouper.PENDING_CHUNK_GRACE_SECONDS))
        assertNull(g.pendingMinTimeSeconds())
        // 新的完整快照仍能照常进来
        val fresh = SyncIds.newId()
        for (l in SyncEnvelope.pack(bytes(20), fresh)) g.offer(l, 5_000L)
        assertEquals(listOf(fresh), g.completedSnapshots().map { it.first })
    }

    @Test
    fun missingChunkNeverCompletes() {
        val pkg = bytes(9000)
        val lines = SyncEnvelope.pack(pkg, SyncIds.newId())
        assertTrue(lines.size >= 2)
        val g = SyncEnvelopeGrouper()
        for (l in lines.dropLast(1)) g.offer(l)
        assertTrue(g.completedSnapshots().isEmpty())
    }

    @Test
    fun duplicateIndexWithDifferentPayloadPoisonsTheSnapshot() {
        val pkg = bytes(9000)
        val lines = SyncEnvelope.pack(pkg, SyncIds.newId())
        val g = SyncEnvelopeGrouper()
        g.offer(lines[0])
        // 同一 index、同长度、不同 payload：必须整组毒化
        val c = SyncEnvelope.parse(lines[0])!!
        val badPayload = c.payload.dropLast(1) + (if (c.payload.last() == 'A') 'B' else 'A')
        val poisoned = "${SyncEnvelope.MAGIC}|${c.snapshotId}|${c.index}|${c.total}|${c.totalLength}|$badPayload"
        assertNotNull(SyncEnvelope.parse(poisoned))
        g.offer(poisoned)
        for (l in lines.drop(1)) g.offer(l)
        assertTrue(g.completedSnapshots().isEmpty())
    }

    @Test
    fun badOrUnknownEnvelopesAreIgnoredNotThrown() {
        val sid = SyncIds.newId()
        val good = SyncEnvelope.pack(bytes(10), sid)[0]
        val payload = good.substringAfterLast('|')
        assertNull(SyncEnvelope.parse(""))
        assertNull(SyncEnvelope.parse("hello world"))
        assertNull(SyncEnvelope.parse(good.replaceFirst("BNSYNC-N1", "BNSYNC-N2"))) // 未知版本
        assertNull(SyncEnvelope.parse(good.replaceFirst("BNSYNC-N1", "BNSYNC-N0")))
        assertNull(SyncEnvelope.parse("BNSYNC-N1|$sid|0|1")) // 缺字段
        assertNull(SyncEnvelope.parse("BNSYNC-N1|$sid|0|1|10|$payload|extra")) // 多字段
        assertNull(SyncEnvelope.parse("BNSYNC-N1|not-hex|0|1|10|$payload"))
        assertNull(SyncEnvelope.parse("BNSYNC-N1|$sid|1|1|10|$payload")) // index >= total
        assertNull(SyncEnvelope.parse("BNSYNC-N1|$sid|-1|1|10|$payload"))
        assertNull(SyncEnvelope.parse("BNSYNC-N1|$sid|0|${SyncEnvelope.MAX_NET_CHUNKS + 1}|10|$payload"))
        assertNull(SyncEnvelope.parse("BNSYNC-N1|$sid|0|1|${SyncEnvelope.MAX_NET_B64_CHARS + 1}|$payload"))
        assertNull(SyncEnvelope.parse("BNSYNC-N1|$sid|0|1|10|abc*def")) // 非法 base64url 字符
        assertNull(SyncEnvelope.parse("BNSYNC-N1|$sid|0|1|10|")) // 空 payload
        // 截断的片（payload 变短、但 totalLength 还是原值）：parse 也许仍认得出封套，
        // 但 grouper 拼出来的长度对不上 → 整组毒化，不能交出半包
        val g = SyncEnvelopeGrouper()
        g.offer(good.dropLast(3))
        assertTrue(g.completedSnapshots().isEmpty())
    }

    @Test
    fun reassembledCiphertextThatWasTamperedFailsAeadAndChangesNothing() {
        // 用真加密包做分片，再把一片字节改掉 → AEAD 必须拒绝
        val ledger = SyncLedger()
        ledger.localVersion("1".repeat(32), TodoContent("秘密标题", 1_800_000_000_000L, 30, "秘密备注", "NONE", true), "a".repeat(32), 1L)
        val snapshot = SyncSnapshot.encode(ledger.all())
        val master = ByteArray(32) { (it + 3).toByte() }
        val enc = SyncCrypto.encrypt(snapshot, master)
        val lines = SyncEnvelope.pack(enc, SyncIds.newId())
        // 封套里没有明文标题/备注/钥匙
        val joined = lines.joinToString("\n")
        assertFalse(joined.contains("秘密标题"))
        assertFalse(joined.contains("秘密备注"))
        assertFalse(joined.contains(SyncIds.hex(master)))
        // 改一片 payload 的一个字符，重新组装出来的密文要么 base64 解码失败要么 AEAD 失败；两种都不得成功解密
        val c = SyncEnvelope.parse(lines[0])!!
        val p0 = c.payload
        val mid = p0.length / 2
        val changed = p0.substring(0, mid) + (if (p0[mid] == 'A') 'B' else 'A') + p0.substring(mid + 1)
        val bad = "${SyncEnvelope.MAGIC}|${c.snapshotId}|0|${c.total}|${c.totalLength}|$changed"
        val g = SyncEnvelopeGrouper()
        g.offer(bad)
        for (l in lines.drop(1)) g.offer(l)
        val done = g.completedSnapshots()
        if (done.isNotEmpty()) {
            val ex = try {
                SyncCrypto.decrypt(done[0].second, master)
                null
            } catch (e: SyncFormatException) {
                e
            }
            assertNotNull("被改的密文绝不能被解开", ex)
        }
    }

    @Test
    fun ndjsonParserOnlyTakesOurMessageEvents() {
        val good = SyncEnvelope.pack(bytes(5), SyncIds.newId())[0]
        val raw = listOf(
            "{\"id\":\"x\",\"event\":\"open\",\"message\":\"$good\"}",
            "{\"id\":\"y\",\"event\":\"message\",\"topic\":\"t\",\"message\":\"hello\"}",
            "{\"id\":\"z\",\"event\":\"message\",\"message\":\"$good\"}",
            "not json",
            "",
            "{\"event\":\"keepalive\"}",
            "{\"id\":\"w\",\"event\":\"message\",\"message\":\"BNSYNC-N2 not ours\"}",
            "{\"event\":\"message\",\"message\":\"BNSYNC-N1|truncated\"}"
        ).joinToString("\n")
        val out = SyncNdjson.messageBodies(raw)
        assertEquals(2, out.size)
        assertEquals(good, out[0])
        assertTrue(out.all { it.startsWith(SyncEnvelope.MAGIC) })
        // 超大原始响应不会在这里抛；但明文普通消息不会进来
        assertTrue(SyncNdjson.messageBodies("{\"event\":\"message\",\"message\":\"普通待办正文\"}").isEmpty())

        val parsed = SyncNdjson.messages("{\"id\":\"m1\",\"time\":1765900000,\"event\":\"message\",\"message\":\"$good\"}")
        assertEquals(1, parsed.size)
        assertEquals("m1", parsed[0].id)
        assertEquals(1_765_900_000L, parsed[0].timeSeconds)
        assertEquals(good, parsed[0].body)
    }

    @Test
    fun incrementalCursorUsesOverlapAndNeverMovesBackwardsOrJumpsOnEmpty() {
        assertEquals("all", SyncCursor.sinceParam(0L))
        assertEquals("1000", SyncCursor.sinceParam(1120L))
        assertEquals("1", SyncCursor.sinceParam(1L)) // 不会算成负数/零
        val old = 5_000L
        assertEquals(old, SyncCursor.advance(old, emptyList()))
        assertEquals(old, SyncCursor.advance(old, listOf(SyncRemoteMessage("a", 0L, "x"))))
        assertEquals(old, SyncCursor.advance(old, listOf(SyncRemoteMessage("a", old - 100L, "x"))))
        assertEquals(old + 80L, SyncCursor.advance(old, listOf(
            SyncRemoteMessage("a", old - 20L, "x"),
            SyncRemoteMessage("b", old + 80L, "y")
        )))
    }

    @Test
    fun trackerPublishesOnChangeBackfillOrRefreshButNotOnEverySync() {
        val d0 = "a".repeat(64)
        val d1 = "b".repeat(64)
        val t0 = 1_000_000L
        val tracker = RemoteSyncTracker()
        // 从未发布 → 发一次
        assertTrue(tracker.shouldPublish(d0, t0))
        tracker.onPublished(d0, "9".repeat(32), t0)
        assertTrue(tracker.isNew("1".repeat(32)))
        assertFalse("自己刚发的 snapshotId 已见过", tracker.isNew("9".repeat(32)))
        // 状态没变、还没到刷新时间、没有回补 → 不再发（不会每次打开都发）
        assertFalse(tracker.shouldPublish(d0, t0 + 1000L))
        // 本地状态变了 → 立刻发
        assertTrue(tracker.shouldPublish(d1, t0 + 2000L))
        // 收到比本机旧的新快照 → 必须补发一次，不用等刷新
        tracker.onIncomingApplied(d0, d1)
        assertTrue(tracker.backfillPending())
        assertTrue(tracker.shouldPublish(d1, t0 + 3001L))
        tracker.onPublished(d1, "8".repeat(32), t0 + 4000L)
        assertFalse(tracker.backfillPending())
        assertFalse(tracker.shouldPublish(d1, t0 + 5000L))
        // 收到与本机一致的快照 → 缓存里已有这份状态，不需要回发；也不改本机自己的发布/刷新计时
        tracker.onIncomingApplied(d1, d1)
        assertFalse(tracker.backfillPending())
        assertFalse(tracker.shouldPublish(d1, t0 + 7000L))
        // ntfy 是短期缓存；超过刷新间隔，活着打开 App 时重发当前状态一次
        assertTrue(tracker.shouldPublish(d1, t0 + 4000L + RemoteSyncTracker.REFRESH_INTERVAL_MS))
    }

    @Test
    fun trackerSeenListStaysBoundedAndKeepsNewest() {
        val t = RemoteSyncTracker()
        for (i in 1..(RemoteSyncTracker.MAX_SEEN + 5)) {
            val id = i.toString(16).padStart(32, '0')
            t.markSeen(id)
        }
        assertEquals(RemoteSyncTracker.MAX_SEEN, t.seenSnapshotIds().size)
        // 最老的被挤掉，最新的还在
        assertTrue(t.isNew("0".repeat(31) + "1"))
        assertFalse(t.isNew((RemoteSyncTracker.MAX_SEEN + 5).toString(16).padStart(32, '0')))
    }
}
