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

    @Test
    fun owner_renamed_member_newName_survives_members_olderRevision_echo() {
        val renamed = SpaceDocMerge.renameDeviceByOwner(doc(), owner, member, "妈妈的手机")!!
        assertEquals(5L, renamed.revision)
        // 成员改名前的旧 revision 快照（仍是旧名）在域主改名之后才回来
        val oldMemberSnapshot = doc().copy(publisher = member)
        val merged = SpaceDocMerge.merge(renamed, oldMemberSnapshot, member, owner, "域主手机", 5000)
        assertEquals("旧 revision 的成员快照不能把域主设的新名盖回旧名", "妈妈的手机", merged.device(member)?.name)
        assertEquals("旧回声不能让域主文档 revision 回退或虚增", 5L, merged.revision)
    }

    @Test
    fun anySenders_olderRevision_echo_cannot_rollBack_ownName_sameRevision_selfRename_stillAccepted() {
        val admin = id(2)
        val local = doc().copy(
            revision = 5,
            devices = listOf(
                SpaceDevice(owner, "域主新手机", SyncRole.OWNER),
                SpaceDevice(admin, "管理者手机", SyncRole.ADMIN),
                SpaceDevice(member, "未命名设备", SyncRole.MEMBER)
            )
        )
        // 任意发送者（这里是域主）改名前的旧 revision 快照，不能把本机已记录的新名盖回旧名
        val oldOwnerSnapshot = doc().copy(publisher = owner)
        val merged = SpaceDocMerge.merge(local, oldOwnerSnapshot, owner, admin, "管理者手机", 5000)
        assertEquals("旧 revision 的发送者快照不能回退其新名", "域主新手机", merged.device(owner)?.name)
        assertEquals(5L, merged.revision)

        // 普通成员自改名不 bump revision：同 revision 的发送者自报名字仍须接受
        val before = doc()
        val memberRenamed = SpaceDocMerge.renameDevice(before, member, "成员自改名")!!
        assertEquals(4L, memberRenamed.revision)
        val accepted = SpaceDocMerge.merge(
            before, memberRenamed.copy(publisher = member), member, owner, "域主手机", 6000
        )
        assertEquals("同 revision 的成员自改名仍须接受", "成员自改名", accepted.device(member)?.name)
    }
}
