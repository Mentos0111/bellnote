package com.bellnote.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/** 2026-12-23：域主可改成员设备的显示名（不改设备号）；域主文档的名字权威下发，不被成员本机旧名盖回去。 */
class SyncOwnerRenameDeviceTest {

    private fun id(n: Int): String = n.toString(16).padStart(32, '0')
    private val owner = id(1)
    private val member = id(3)

    private fun doc(): SpaceDoc = SpaceDoc(
        name = "家里的安排",
        ownerDevice = owner,
        revision = 4,
        devices = listOf(
            SpaceDevice(owner, "域主手机", SyncRole.OWNER),
            SpaceDevice(member, "未命名设备", SyncRole.MEMBER)
        )
    )

    @Test
    fun owner_can_rename_member_display_name_only() {
        val next = SpaceDocMerge.renameDeviceByOwner(doc(), owner, member, "  妈妈的手机  ")
        assertNotNull(next)
        assertEquals("妈妈的手机", next!!.device(member)?.name)
        assertEquals(member, next.device(member)?.deviceId)
        assertEquals(SyncRole.MEMBER, next.device(member)?.role)
        assertEquals(5L, next.revision)
    }

    @Test
    fun nonOwner_cannot_rename_or_blank_or_overlong() {
        assertNull(SpaceDocMerge.renameDeviceByOwner(doc(), member, owner, "被改了"))
        assertNull(SpaceDocMerge.renameDeviceByOwner(doc(), owner, member, "  "))
        assertNull(SpaceDocMerge.renameDeviceByOwner(doc(), owner, member, "超".repeat(25)))
        assertNull(SpaceDocMerge.renameDeviceByOwner(doc(), owner, id(99), "不存在的设备"))
    }

    @Test
    fun member_merge_keeps_owner_set_name_and_does_not_overwrite_with_localName() {
        val renamed = SpaceDocMerge.renameDeviceByOwner(doc(), owner, member, "妈妈的手机")!!
        val incoming = renamed.copy(publisher = owner)
        // 成员本机仍叫「未命名设备」；收到域主的新文档后必须采用域主给的名字
        val merged = SpaceDocMerge.merge(doc(), incoming, owner, member, "未命名设备", 5000)
        assertEquals("妈妈的手机", merged.device(member)?.name)
        // 采用之后，成员自己再改名仍照常生效（不被旧的域主文档拉回去）
        val selfRenamed = SpaceDocMerge.renameDevice(merged, member, "我的新名字")
        assertNotNull(selfRenamed)
        assertEquals("我的新名字", selfRenamed!!.device(member)?.name)
        // 同一 revision 的域主旧快照（名字还是旧的）不能再把成员刚改的名字盖回去
        val staleOwnerDoc = merged.copy(publisher = owner) // rev 5，成员名仍是域主改的名字
        val afterStale = SpaceDocMerge.merge(selfRenamed, staleOwnerDoc, owner, member, "我的新名字", 6000)
        assertEquals("我的新名字", afterStale.device(member)?.name)
    }
}
