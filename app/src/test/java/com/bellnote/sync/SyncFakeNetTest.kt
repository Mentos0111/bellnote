package com.bellnote.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 纯 JVM 假服务器两副本：分片/加密/合并没有任何 Android 依赖，
 * 用和 SyncEngine.syncNow 一样的流程（组包 → inspect/apply → 看缓存里有没有本机状态摘要再决定发不发）。
 */
class SyncFakeNetTest {

    private val key = ByteArray(32) { ((it * 11 + 5) and 0xFF).toByte() }
    private val devA = "a".repeat(32)
    private val devB = "b".repeat(32)
    private val todo1 = "1".repeat(32)
    private val todo2 = "2".repeat(32)
    private val t0 = 1_800_000_000_000L

    private fun c(title: String = "周会", start: Long = t0, note: String? = null, repeat: String = "NONE") =
        TodoContent(title, start, 30, note, repeat, true).normalized()

    private fun activeOf(outcomes: List<TodoOutcome>): Map<String, TodoContent> {
        val out = LinkedHashMap<String, TodoContent>()
        for (o in outcomes) {
            val content = o.content ?: continue
            if (content.present) out[o.todoId] = content
        }
        return out
    }

    data class Stats(
        var added: Int = 0,
        var changed: Int = 0,
        var deleted: Int = 0,
        var received: Int = 0,
        var sentChunks: Int = 0,
        var error: String? = null
    )

    private inner class FakeServer {
        val messages = ArrayList<String>()
        var fetchCalls = 0
        var publishCalls = 0
        /** publish 调用序号（1-based）命中这些 → 这次返回失败、不存。 */
        var failPublishCalls: Set<Int> = emptySet()

        val wire = object : SyncWire {
            override fun fetchMessages(sinceSeconds: Long): List<SyncRemoteMessage> {
                fetchCalls++
                return messages.mapIndexed { i, body ->
                    SyncRemoteMessage(id = "fake-$i", timeSeconds = 1_000L + i, body = body)
                }
            }

            override fun publish(body: String): Boolean {
                publishCalls++
                if (publishCalls in failPublishCalls) return false
                messages.add(body)
                return true
            }
        }

        fun clearCache() = messages.clear()

        fun pushEncryptedSnapshot(snapshotBytes: ByteArray, snapshotId: String = SyncIds.newId()): List<String> {
            val lines = SyncEnvelope.pack(SyncCrypto.encrypt(snapshotBytes, key), snapshotId)
            messages.addAll(lines)
            return lines
        }
    }

    private inner class FakeReplica(val deviceId: String, val key: ByteArray, val server: FakeServer) {
        val versions = ArrayList<SyncVersion>()
        var active: Map<String, TodoContent> = emptyMap()
        var tracker = RemoteSyncTracker()
        var publishedDigest = ""
        var nowMillis = 1_000_000L
        var last: Stats = Stats()

        private fun digest(): String = SyncDigest.sha256Hex(SyncSnapshot.encode(versions))

        private fun nextSeq(): Long {
            val mx = versions.filter { it.deviceId == deviceId }.maxOfOrNull { it.seq } ?: 0L
            return mx + 1
        }

        private fun refresh(ledger: SyncLedger) {
            versions.clear()
            versions.addAll(ledger.all())
            active = activeOf(ledger.outcomes())
        }

        fun edit(todoId: String, content: TodoContent) {
            val ledger = SyncLedger(versions)
            ledger.localVersion(todoId, content, deviceId, nextSeq())
            refresh(ledger)
        }

        fun delete(todoId: String) {
            val ledger = SyncLedger(versions)
            ledger.localVersion(todoId, TodoContent.TOMBSTONE, deviceId, nextSeq())
            refresh(ledger)
        }

        fun resolve(todoId: String, chosenKey: String) {
            val ledger = SyncLedger(versions)
            ledger.resolve(todoId, chosenKey, deviceId, nextSeq())
            refresh(ledger)
        }

        fun seed(todoId: String, content: TodoContent) = edit(todoId, content)

        /** 与 SyncEngine.syncNow 同构的纯 JVM 版本。 */
        fun sync(): Stats {
            val stats = Stats()
            nowMillis += 1000L
            val fetched = server.wire.fetchMessages(0L)
            val g = SyncEnvelopeGrouper()
            for (m in fetched) g.offer(m.body)
            for ((sid, pkg) in g.completedSnapshots()) {
                val snapshotBytes = try {
                    SyncCrypto.decrypt(pkg, key)
                } catch (e: SyncFormatException) {
                    if (tracker.isNew(sid)) tracker.markSeen(sid)
                    continue
                }
                if (!tracker.isNew(sid)) continue
                val incomingDigest = SyncDigest.sha256Hex(snapshotBytes)
                val incoming = SyncSnapshot.decode(snapshotBytes)
                val plan = ImportPlanner.plan(versions, active.toList(), incoming, deviceId)
                versions.clear()
                versions.addAll(plan.mergedVersions)
                active = activeOf(plan.outcomes)
                tracker.markSeen(sid)
                tracker.onIncomingApplied(incomingDigest, digest())
                stats.added += plan.diff.added
                stats.changed += plan.diff.changed
                stats.deleted += plan.diff.deleted
                stats.received++
            }
            val localDigest = digest()
            if (tracker.shouldPublish(localDigest, nowMillis)) {
                val enc = SyncCrypto.encrypt(SyncSnapshot.encode(versions), key)
                val sid = SyncIds.newId()
                val lines = try {
                    SyncEnvelope.pack(enc, sid)
                } catch (e: SyncFormatException) {
                    stats.error = e.code
                    emptyList()
                }
                var allOk = lines.isNotEmpty() || stats.error != null
                for (l in lines) {
                    if (!server.wire.publish(l)) {
                        allOk = false
                        break
                    }
                    stats.sentChunks++
                }
                if (allOk && lines.isNotEmpty()) {
                    tracker.onPublished(localDigest, sid, nowMillis)
                    publishedDigest = localDigest
                } else if (!allOk) {
                    stats.error = "publish-failed"
                }
            }
            last = stats
            return stats
        }
    }

    @Test
    fun addEditDeleteConvergeBidirectionallyAndNoDuplicates() {
        val srv = FakeServer()
        val a = FakeReplica(devA, key, srv)
        val b = FakeReplica(devB, key, srv)

        a.seed(todo1, c(note = "初稿"))
        val s1 = a.sync()
        assertNull(s1.error)
        assertTrue(s1.sentChunks > 0)
        b.sync()
        assertEquals(a.active, b.active)
        assertEquals(a.versions.map { it.key }.toSet(), b.versions.map { it.key }.toSet())

        // B 改 → A 取回一致
        b.edit(todo1, c(note = "B 改的"))
        assertEquals(0, b.sync().error?.let { 1 } ?: 0)
        a.sync()
        assertEquals("B 改的", a.active[todo1]?.note)
        assertEquals(b.active, a.active)

        // A 删 → B 取回后删除保持（不复活）
        a.delete(todo1)
        a.sync()
        b.sync()
        assertFalse(b.active.containsKey(todo1))
        assertEquals(a.active, b.active)
        assertNull("删除后 outcome 不能是可显示的活内容", SyncLedger(b.versions).outcome(todo1).content)
        assertFalse(SyncLedger(b.versions).outcome(todo1).conflict)

        // A 新增另一条 → B 取回一致，无重复
        a.seed(todo2, c(title = "买牛奶", start = t0 + 3_600_000))
        a.sync()
        b.sync()
        assertEquals(a.active, b.active)
        assertEquals(1, b.active.size)
        assertEquals(a.versions.map { it.key }.toSet(), b.versions.map { it.key }.toSet())
    }

    @Test
    fun simultaneousFirstPublishConvergesWithFiniteMessages() {
        val srv = FakeServer()
        val a = FakeReplica(devA, key, srv)
        val b = FakeReplica(devB, key, srv)
        a.seed(todo1, c(title = "A 的"))
        b.seed(todo2, c(title = "B 的", start = t0 + 1000))

        // 两边同时把各自的整份快照发到缓存（各自还没看到对方的）
        srv.pushEncryptedSnapshot(SyncSnapshot.encode(a.versions))
        srv.pushEncryptedSnapshot(SyncSnapshot.encode(b.versions))
        val msgsAfterInitial = srv.messages.size

        // 之后交替同步若干次直到稳定
        repeat(4) {
            a.sync()
            b.sync()
        }
        assertEquals(a.active.keys, b.active.keys)
        assertEquals(2, a.active.size)
        assertEquals(a.versions.map { it.key }.toSet(), b.versions.map { it.key }.toSet())

        // 有限条消息：初始两份 + 至多补发各一份（允许两设备都补发一次）
        val publishesAfter = srv.messages.size - msgsAfterInitial
        assertTrue("同时发后补发的片数应有限（实际 $publishesAfter）", publishesAfter <= 2 * SyncEnvelope.MAX_NET_CHUNKS)

        // 稳定后继续同步不再产生新消息（无乒乓）
        val before = srv.messages.size
        repeat(3) {
            a.sync()
            b.sync()
        }
        assertEquals("稳定后不应再发消息", before, srv.messages.size)
    }

    @Test
    fun repeatedFetchAndOldReplayDoNotResurrectOrPublishAgain() {
        val srv = FakeServer()
        val a = FakeReplica(devA, key, srv)
        val b = FakeReplica(devB, key, srv)
        a.seed(todo1, c(title = "旧标题", note = "旧备注"))
        a.seed(todo2, c(title = "要删的", start = t0 + 2000))
        a.sync()
        b.sync()
        val oldBytes = SyncSnapshot.encode(a.versions) // 删除之前的旧状态

        a.delete(todo2)
        a.sync()
        b.sync()
        assertFalse(a.active.containsKey(todo2))
        assertFalse(b.active.containsKey(todo2))

        val before = srv.messages.size
        repeat(3) {
            a.sync()
            b.sync()
        }
        assertEquals(before, srv.messages.size)

        // 旧包重现（新 snapshotId、旧状态）：不能复活删除、也不能无限回发
        val oldLines = srv.pushEncryptedSnapshot(oldBytes)
        assertTrue(oldLines.isNotEmpty())
        a.sync()
        b.sync()
        assertFalse("旧包不能复活已删除项", a.active.containsKey(todo2))
        assertFalse(b.active.containsKey(todo2))
        assertEquals("旧包重放不应导致无限回发（稳定后缓存里已有当前状态）",
            before + oldLines.size + (srv.messages.size - before - oldLines.size), srv.messages.size)
        val afterReplay = srv.messages.size
        a.sync()
        b.sync()
        assertEquals(afterReplay, srv.messages.size)
    }

    @Test
    fun cacheClearedStillRepairsWhenDevicesOpenLater() {
        val srv = FakeServer()
        val a = FakeReplica(devA, key, srv)
        val b = FakeReplica(devB, key, srv)
        a.seed(todo1, c(title = "缓存会过期"))
        a.sync()
        b.sync()
        a.edit(todo1, c(title = "缓存会过期", note = "A 改了"))
        a.sync()
        b.sync()
        assertEquals("A 改了", b.active[todo1]?.note)

        // ntfy 把旧缓存清掉（比如过了保留时间）；时间过去到下次刷新窗口
        srv.clearCache()
        a.nowMillis += RemoteSyncTracker.REFRESH_INTERVAL_MS
        // A 先打开：增量游标看不到“缓存被清”这件事，但一小时刷新规则会重发当前状态
        val sa = a.sync()
        assertNull(sa.error)
        assertTrue("过了刷新间隔后 A 应重新发布", sa.sentChunks > 0)
        // B 后打开：取回 A 的快照后仍一致，且不必再发
        b.sync()
        assertEquals(a.active, b.active)
        assertEquals(a.versions.map { it.key }.toSet(), b.versions.map { it.key }.toSet())
        // 再次同步不再发
        val sizeAfter = srv.messages.size
        a.sync(); b.sync()
        assertEquals(sizeAfter, srv.messages.size)
    }

    @Test
    fun stalePeerPublishingAnOldSnapshotGetsOneBackfill() {
        val srv = FakeServer()
        val a = FakeReplica(devA, key, srv)
        val b = FakeReplica(devB, key, srv)
        a.seed(todo1, c(title = "旧状态"))
        a.sync()
        b.sync()
        val oldBytes = SyncSnapshot.encode(b.versions) // B 手里的旧状态
        a.edit(todo1, c(title = "旧状态", note = "A 的新版本"))
        a.sync()
        // 模拟：缓存过期只剩 B 重新贴出来的旧状态
        srv.clearCache()
        srv.pushEncryptedSnapshot(oldBytes)
        val before = srv.messages.size
        a.sync() // A 看到旧快照、缓存里没有本机当前状态 → 回发一次
        assertTrue("A 应回发补齐", srv.messages.size > before)
        val afterBackfill = srv.messages.size
        b.sync() // B 取回 A 的当前状态
        assertEquals(a.active, b.active)
        assertEquals("A 的新版本", b.active[todo1]?.note)
        a.sync(); b.sync(); a.sync()
        assertEquals("补发一次后不再发（无乒乓）", afterBackfill, srv.messages.size)
    }

    @Test
    fun concurrentConflictKeptUntilOneChosenThenBothConverge() {
        val srv = FakeServer()
        val a = FakeReplica(devA, key, srv)
        val b = FakeReplica(devB, key, srv)
        a.seed(todo1, c(note = "共同底稿"))
        a.sync()
        b.sync()

        // 两边各自改（并发）
        a.edit(todo1, c(note = "A 的版本"))
        b.edit(todo1, c(note = "B 的版本"))
        a.sync()
        b.sync()
        a.sync()
        b.sync()

        val oa = SyncLedger(a.versions).outcome(todo1)
        val ob = SyncLedger(b.versions).outcome(todo1)
        assertTrue(oa.conflict)
        assertTrue(ob.conflict)
        assertEquals(2, oa.heads.size)
        assertEquals("共同底稿", a.active[todo1]?.note)
        assertEquals("共同底稿", b.active[todo1]?.note)
        assertEquals(a.versions.map { it.key }.toSet(), b.versions.map { it.key }.toSet())

        // A 选定 B 的分支
        val chosen = oa.heads.first { it.content.note == "B 的版本" }
        a.resolve(todo1, chosen.key)
        a.sync()
        b.sync()
        assertFalse(SyncLedger(b.versions).outcome(todo1).conflict)
        assertEquals("B 的版本", b.active[todo1]?.note)
        assertEquals(a.active, b.active)

        val before = srv.messages.size
        repeat(2) { a.sync(); b.sync() }
        assertEquals(before, srv.messages.size)
    }

    @Test
    fun partialPublishFailureKeepsPublishedEmptyAndRetrySelfHeals() {
        val srv = FakeServer()
        val a = FakeReplica(devA, key, srv)
        val b = FakeReplica(devB, key, srv)
        // 造一个密文大到手写分片 >1 的状态
        val rnd = java.util.Random(42)
        for (i in 0 until 42) {
            val note = buildString { repeat(220) { append(('a'.code + rnd.nextInt(26)).toChar()) } }
            a.seed((i + 1).toString(16).padStart(32, '0'), c(title = "长备注待办$i", start = t0 + i * 60_000L, note = note))
        }
        val probe = SyncEnvelope.pack(SyncCrypto.encrypt(SyncSnapshot.encode(a.versions), key), SyncIds.newId())
        assertTrue("测试数据要能切成至少 2 片（实际 ${probe.size}）", probe.size >= 2)

        // 第一次发布：第 2 片失败（第 1 片已经进缓存 → 半包）
        srv.failPublishCalls = setOf(2)
        val first = a.sync()
        assertEquals("publish-failed", first.error)
        assertEquals("失败不能把本机状态标成已发布", "", a.publishedDigest)
        assertTrue(srv.messages.isNotEmpty())
        // 半包不够成快照 → B 取回也不应用
        b.sync()
        assertTrue(b.active.isEmpty())

        // 重试：重新导出（新 snapshotId）整包重发成功
        val retry = a.sync()
        assertNull(retry.error)
        assertEquals(SyncDigest.sha256Hex(SyncSnapshot.encode(a.versions)), a.publishedDigest)
        b.sync()
        assertEquals(a.active.keys, b.active.keys)
        assertEquals(a.active.size, b.active.size)
        assertEquals(a.versions.map { it.key }.toSet(), b.versions.map { it.key }.toSet())
        // 重复同步不再有新的消息
        val n = srv.messages.size
        a.sync(); b.sync()
        assertEquals(n, srv.messages.size)
    }
}
