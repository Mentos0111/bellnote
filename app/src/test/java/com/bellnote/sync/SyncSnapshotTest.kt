package com.bellnote.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 快照二进制格式 + 字段校验：坏数据一律拒绝，不部分接收。
 */
class SyncSnapshotTest {

    private val devA = "a".repeat(32)
    private val todo1 = "1".repeat(32)
    private val todo2 = "2".repeat(32)
    private val start = 1_800_000_000_000L

    private fun version(
        todoId: String,
        title: String,
        note: String? = null,
        seq: Long = 1L,
        device: String = devA,
        startMillis: Long = start,
        duration: Int = 30,
        repeat: String = "NONE"
    ): SyncVersion = SyncVersion(
        todoId, device, seq, mapOf(device to seq),
        TodoContent(title, startMillis, duration, note, repeat, true).normalized()
    )

    private fun expectCode(expected: String, block: () -> Unit) {
        val ex = try {
            block()
            null
        } catch (e: SyncFormatException) {
            e
        }
        assertEquals("expected SyncFormatException($expected)", expected, ex?.code)
    }

    @Test
    fun roundTripKeepsAllFieldsUnicodeAndNewlines() {
        val ledger = SyncLedger()
        ledger.localVersion(
            todo1,
            TodoContent("写周报", start, 45, "第一行\n第二行 \"引号\" \t tab 😀", "MONTHLY", true),
            devA, 1L
        )
        ledger.localVersion(todo1, TodoContent.TOMBSTONE, devA, 2L)
        ledger.localVersion(
            todo2,
            TodoContent("买牛奶", start + 60_000, 15, null, "DAILY", true),
            devA, 3L
        )
        val snapshot = SyncSnapshot.encode(ledger.all())
        val decoded = SyncSnapshot.decode(snapshot)
        assertEquals(ledger.all(), decoded)
        assertEquals("第一行\n第二行 \"引号\" \t tab 😀", decoded.first { it.content.present }.content.note)
    }

    @Test
    fun emptySnapshotRoundTrips() {
        val bytes = SyncSnapshot.encode(emptyList())
        assertTrue(bytes.size > 10)
        assertEquals(emptyList<SyncVersion>(), SyncSnapshot.decode(bytes))
    }

    @Test
    fun unknownVersionAndBadMagicAreRejected() {
        val bytes = SyncSnapshot.encode(listOf(version(todo1, "标题")))
        expectCode("bad-magic") { SyncSnapshot.decode(bytes.copyOf().also { it[0] = 'X'.code.toByte() }) }
        // 2 现在是合法的日历扩展格式 v2；未知版本用 9
        expectCode("bad-version") { SyncSnapshot.decode(bytes.copyOf().also { it[8] = 9 }) }
    }

    @Test
    fun trailingBytesAndTruncationAreRejected() {
        val bytes = SyncSnapshot.encode(listOf(version(todo1, "标题")))
        expectCode("trailing-bytes") { SyncSnapshot.decode(bytes + byteArrayOf(0)) }
        expectCode("truncated") { SyncSnapshot.decode(bytes.copyOf(bytes.size - 1)) }
        expectCode("truncated") { SyncSnapshot.decode(bytes.copyOf(11)) }
        expectCode("bad-count") { SyncSnapshot.decode(bytes.copyOf().also { it[9] = 0x7F.toByte(); it[10] = 0xFF.toByte(); it[11] = 0xFF.toByte(); it[12] = 0xFF.toByte() }) }
    }

    @Test
    fun shuffledOrDuplicateRecordsAreRejected() {
        val v1 = version(todo1, "AAAA", seq = 1)
        val v2 = version(todo2, "BBBB", seq = 2)
        val bytes = SyncSnapshot.encode(listOf(v1, v2))
        val body = bytes.copyOfRange(13, bytes.size)
        assertTrue(body.size % 2 == 0)
        val half = body.size / 2
        val prefix = bytes.copyOfRange(0, 13)
        val swapped = prefix + body.copyOfRange(half, body.size) + body.copyOfRange(0, half)
        expectCode("bad-order") { SyncSnapshot.decode(swapped) }

        // 同一条记录重复两次（count=2）
        val record = SyncSnapshot.encode(listOf(v1)).copyOfRange(13, SyncSnapshot.encode(listOf(v1)).size)
        val duplicated = prefix + record + record
        expectCode("bad-order") { SyncSnapshot.decode(duplicated) }
    }

    @Test
    fun encodeRejectsDuplicateVersion() {
        val v = version(todo1, "标题")
        expectCode("duplicate-version") { SyncSnapshot.encode(listOf(v, v.copy())) }
    }

    @Test
    fun oversizedSnapshotIsRejected() {
        expectCode("too-large") { SyncSnapshot.decode(ByteArray(SyncLimits.MAX_SNAPSHOT_BYTES + 1)) }
    }

    @Test
    fun invalidContentFieldsAreRejectedWithTypedCodes() {
        val base = TodoContent("标题", start, 30, null, "NONE", true)
        assertNull(SyncValidate.content(base))

        assertNotNull(SyncValidate.content(base.copy(title = "")))
        assertNotNull(SyncValidate.content(base.copy(title = "   ")))
        assertNotNull(SyncValidate.content(base.copy(title = " 标题 ")))
        assertNotNull(SyncValidate.content(base.copy(title = "标".repeat(SyncLimits.MAX_TITLE_CHARS + 1))))
        assertNotNull(SyncValidate.content(base.copy(title = "标\u0000题")))
        assertNotNull(SyncValidate.content(base.copy(startMillis = 0)))
        assertNotNull(SyncValidate.content(base.copy(startMillis = SyncLimits.MAX_START_MILLIS + 1)))
        assertNotNull(SyncValidate.content(base.copy(durationMinutes = 0)))
        assertNotNull(SyncValidate.content(base.copy(durationMinutes = -1)))
        assertNotNull(SyncValidate.content(base.copy(durationMinutes = SyncLimits.MAX_DURATION_MINUTES + 1)))
        assertNotNull(SyncValidate.content(base.copy(note = "注".repeat(SyncLimits.MAX_NOTE_CHARS + 1))))
        assertNotNull(SyncValidate.content(base.copy(repeat = "HOURLY")))
        assertNotNull(SyncValidate.content(base.copy(repeat = "")))
        // M6 返工：墓碑可以带被删那一条的原字段（用于首认领 exact 匹配），零值老墓碑也合法。
        assertNull(SyncValidate.content(TodoContent.TOMBSTONE.copy(title = "旧标题", startMillis = start, durationMinutes = 30)))
        assertNotNull(SyncValidate.content(TodoContent.TOMBSTONE.copy(startMillis = 5)))
        assertNotNull(SyncValidate.content(TodoContent.TOMBSTONE.copy(title = "标".repeat(SyncLimits.MAX_TITLE_CHARS + 1))))
        assertNotNull(SyncValidate.content(TodoContent.TOMBSTONE.copy(durationMinutes = -1)))
        assertNull(SyncValidate.content(TodoContent.TOMBSTONE))
        assertNull(SyncValidate.content(base.copy(note = "备注".repeat(100))))
    }

    @Test
    fun invalidVersionFieldsAreRejected() {
        val good = version(todo1, "标题")
        assertNull(SyncValidate.version(good))
        assertNotNull(SyncValidate.version(good.copy(todoId = "not-hex")))
        assertNotNull(SyncValidate.version(good.copy(todoId = "A".repeat(32))))
        assertNotNull(SyncValidate.version(good.copy(deviceId = "xyz")))
        assertNotNull(SyncValidate.version(good.copy(seq = 0)))
        assertNotNull(SyncValidate.version(good.copy(vector = emptyMap())))
        assertNotNull(SyncValidate.version(good.copy(vector = mapOf("c".repeat(32) to 1L))))
        assertNotNull(SyncValidate.version(good.copy(vector = mapOf(devA to 0L))))
        assertNotNull(SyncValidate.version(good.copy(vector = mapOf(devA to 1L, "not-hex" to 1L))))
        assertNotNull(SyncValidate.version(good.copy(content = good.content.copy(repeat = "SECOND"))))
        expectCode("bad-duration") {
            SyncSnapshot.encode(listOf(good.copy(content = good.content.copy(durationMinutes = 0))))
        }
        expectCode("bad-title") {
            SyncSnapshot.encode(listOf(good.copy(content = good.content.copy(title = ""))))
        }
    }

    @Test
    fun spaceDocBeyond16KB_usesV4AndRoundTrips_whileSmallDocsStayV3() {
        fun docWith(events: Int): SpaceDoc {
            val ids = (1..events).map { it.toString(16).padStart(32, '0') }
            return SpaceDoc(
                name = "大空间", ownerDevice = devA, revision = 1L,
                devices = listOf(SpaceDevice(devA, "手机", SyncRole.OWNER)),
                events = ids.associateWith {
                    EventMeta(it, devA, EventSyncPolicy(enabled = true, targets = null), rev = 1L, updatedBy = devA)
                }
            )
        }
        val small = docWith(2)
        val smallBytes = SyncSnapshot.encode(emptyList(), small)
        assertEquals("小文档仍用 v3，老客户端可读", SyncSnapshot.FORMAT_VERSION_V3, SyncSnapshot.formatVersionOf(smallBytes))
        assertEquals(small, SyncSnapshot.decodeWithDoc(smallBytes).second)

        // 超过 u16 字符串 16KB 上限的空间文档（审查员 D 的 2 设备 147 条已复现 bad-string）。
        val big = docWith(200)
        val bigBytes = SyncSnapshot.encode(emptyList(), big)
        assertEquals("超过 16KB 的空间文档用 v4 长度字段", 4, SyncSnapshot.formatVersionOf(bigBytes))
        assertEquals(big, SyncSnapshot.decodeWithDoc(bigBytes).second)
        expectCode("trailing-bytes") { SyncSnapshot.decodeWithDoc(bigBytes + byteArrayOf(7)) }
    }
}
