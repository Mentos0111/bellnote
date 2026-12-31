package com.bellnote.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * bellnote+allDay 的新旧版互操作（≤3.22.3 收到 kind=bellnote 且 allDay=true 会判 bad-kind、整份拒收）。
 * 策略：设备在空间文档 dev= 第 7 列自报 allDaySync=1；只要空间里还有一台旧版（缺列=false），
 * 新版暂缓发送 bellnote+allDay 版本（本地数据保留），旧版升级后自动恢复。
 */
class SyncAllDayCompatTest {

    private val devA = "a".repeat(32)
    private val devB = "b".repeat(32)
    private val todoId = "1".repeat(32)
    private val start = 1_800_000_000_000L

    private fun content(allDay: Boolean) = TodoContent(
        "待办", start, if (allDay) 1440 else 30, null, "NONE", true,
        allDay = allDay
    ).normalized()

    private fun doc(a: Boolean, b: Boolean, publisher: String = ""): SpaceDoc = SpaceDoc(
        name = "空间", ownerDevice = devA, devices = listOf(
            SpaceDevice(devA, "A", SyncRole.OWNER, allDaySync = a),
            SpaceDevice(devB, "B", SyncRole.MEMBER, allDaySync = b)
        ), publisher = publisher
    )

    private fun version(c: TodoContent, dev: String = devA) =
        SyncVersion(todoId, dev, 1L, mapOf(dev to 1L), c)

    /** 旧版解码器：dev= 只认前 6 列（第 7 列能力列被忽略）。 */
    private fun oldDocText(): String = SpaceDocCodec.encode(doc(true, true)).lines().joinToString("\n") { line ->
        if (line.startsWith("dev=")) line.split("\t").take(6).joinToString("\t") else line
    }

    @Test
    fun `新空间文档编码解码保留能力位`() {
        val back = SpaceDocCodec.decode(SpaceDocCodec.encode(doc(true, false)))
        assertNotNull(back)
        assertTrue(back!!.device(devA)!!.allDaySync)
        assertFalse(back.device(devB)!!.allDaySync)
    }

    @Test
    fun `旧文档缺能力列按旧版处理`() {
        val old = SpaceDocCodec.decode(oldDocText())
        assertNotNull(old)
        assertFalse("旧文档没有第 7 列 → 不能当新版", old!!.device(devA)!!.allDaySync)
        assertFalse(old.allDevicesSupportBellnoteAllDay())
        assertFalse(SyncBellnoteAllDay.allowed(old))
    }

    @Test
    fun `全部新版才发 bellnote 全天 旧版在场时暂缓并保留定时版本`() {
        assertEquals("两台 3.22.4 才允许发全天", listOf(true, false), listOf(
            SyncBellnoteAllDay.allowed(doc(true, true)), SyncBellnoteAllDay.allowed(doc(true, false))
        ))
        val versions = listOf(version(content(true)), version(content(false)).copy(todoId = "2".repeat(32)))
        val blocked = SyncBellnoteAllDay.filterOutgoingVersions(doc(true, false), versions, devA)
        assertEquals(1, blocked.size)
        assertEquals("全天版本被暂缓，定时版本照常发", false, blocked.single().content.allDay)
        val open = SyncBellnoteAllDay.filterOutgoingVersions(doc(true, true), versions, devA)
        assertEquals(2, open.size)
    }

    @Test
    fun `旧版解码规则会拒收 bellnote 全天 所以过滤后旧版不会整份被拒`() {
        fun oldClientAccepts(c: TodoContent): Boolean =
            !(c.kind == TodoContent.KIND_BELLNOTE && c.allDay)
        val versions = listOf(version(content(true)), version(content(false)).copy(todoId = "2".repeat(32)))
        val filtered = SyncBellnoteAllDay.filterOutgoingVersions(doc(true, false), versions, devA)
        assertTrue("过滤后不得再含旧版会拒收的记录", filtered.all { oldClientAccepts(it.content) })
        assertFalse("未过滤时旧版确实会 bad-kind", oldClientAccepts(content(true)))
        // 旧快照（bellnote 定时）新版正常解
        val oldSnapshot = SyncSnapshot.encode(filtered, doc(false, false))
        val (decoded, _) = SyncSnapshot.decodeWithDoc(oldSnapshot)
        assertEquals(filtered, decoded)
    }

    @Test
    fun `旧版发布者自报缺列会让新版把它的能力降回 false`() {
        val local = doc(true, true)
        val incoming = SpaceDocCodec.decode(oldDocText())!!.copy(publisher = devB, revision = local.revision)
        val merged = SpaceDocMerge.merge(local, incoming, devB, devA, "A", 100L)
        assertFalse("旧版 B 重新发布后 A 必须看到 B 不支持全天", merged.device(devB)!!.allDaySync)
        assertTrue("本机 A 始终自报支持", merged.device(devA)!!.allDaySync)
        assertFalse(merged.allDevicesSupportBellnoteAllDay())
    }

    @Test
    fun `旧版域主发布的权威文档让新版保守降级`() {
        val local = doc(true, true).copy(ownerDevice = devB, devices = listOf(
            SpaceDevice(devA, "A", SyncRole.MEMBER, allDaySync = true),
            SpaceDevice(devB, "B", SyncRole.OWNER, allDaySync = true)
        ))
        val incoming = SpaceDocCodec.decode(oldDocText())!!.copy(
            ownerDevice = devB, publisher = devB,
            devices = listOf(
                SpaceDevice(devA, "A", SyncRole.MEMBER, allDaySync = false),
                SpaceDevice(devB, "B", SyncRole.OWNER, allDaySync = false)
            )
        )
        val merged = SpaceDocMerge.merge(local, incoming, devB, devA, "A", 100L)
        assertFalse(merged.allDevicesSupportBellnoteAllDay())
        assertFalse(merged.device(devB)!!.allDaySync)
        // 旧域主的权威文档没带本机能力列 → 合并结果保守为 false；本机发布/摘要时 touchLocal 重新自报 true。
        assertFalse(merged.device(devA)!!.allDaySync)
        assertTrue(merged.touchLocal(devA, "A", 101L).device(devA)!!.allDaySync)
    }

    @Test
    fun `touchLocal 自报能力_TodoSpec 采集链路带全天`() {
        val touched = SpaceDoc(ownerDevice = devA, devices = listOf(SpaceDevice(devA, "A", SyncRole.OWNER))).touchLocal(devA, "A", 1L)
        assertTrue(touched.device(devA)!!.allDaySync)
        val spec = com.bellnote.data.TodoSpec("全天", start, 1440, null, com.bellnote.data.RepeatRule.NONE, allDay = true)
        val c = SyncWriteGuard.contentOf(spec)
        assertTrue(c.allDay)
        assertTrue(SyncValidate.content(c) == null)
    }
}
