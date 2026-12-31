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
        assertEquals("域主改名要把名字来源版本锚在新 revision", 5L, next.device(member)?.nameRev)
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
                SpaceDevice(owner, "域主新手机", SyncRole.OWNER, nameRev = 5),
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

    @Test
    fun member_selfRename_survivesOwnerUnrelatedRevisionBump() {
        // 成员在 rev=4 自改名（普通成员按设计不升 revision）；域主还没收到，就先因别的事把文档升到 rev=5。
        val memberRenamed = SpaceDocMerge.renameDevice(doc(), member, "成员新名")!!
        val ownerBumped = SpaceDocMerge.rename(doc(), owner, "新空间名")!!
        assertEquals(4L, memberRenamed.revision)
        assertEquals(5L, ownerBumped.revision)

        // 域主随后收到成员 rev=4 的旧快照：名字归属没被域主的「无关 bump」改过，仍应接受并广播 rev=6。
        val merged = SpaceDocMerge.merge(
            ownerBumped, memberRenamed.copy(publisher = member), member, owner, "域主手机", 5000
        )
        assertEquals("成员自改名不能因域主无关 revision 提升而丢失", "成员新名", merged.device(member)?.name)
        assertEquals(6L, merged.revision)
        assertEquals("新空间名", merged.name)

        // 成员收到域主广播后，两端收敛到成员的新名。
        val onMember = SpaceDocMerge.merge(
            memberRenamed, merged.copy(publisher = owner), owner, member, "成员新名", 6000
        )
        assertEquals("成员新名", onMember.device(member)?.name)
        assertEquals(6L, onMember.revision)
    }

    @Test
    fun owner_rename_is_not_undone_by_member_echo_at_old_or_intermediate_revision_after_accepting_selfRename() {
        val renamed = SpaceDocMerge.renameDeviceByOwner(doc(), owner, member, "域主新名")!!
        // 成员改名前（rev=4）的回声不应把域主新名盖回去。
        val oldEcho = doc().copy(publisher = member)
        val afterOld = SpaceDocMerge.merge(renamed, oldEcho, member, owner, "域主手机", 5000)
        assertEquals("域主新名", afterOld.device(member)?.name)
        assertEquals(5L, afterOld.revision)

        // 域主吸收成员 rev=4 自改名并广播 rev=6 后，成员收到域主无关 bump rev=5（旧名）再发出的回声，
        // 已被锚在 rev=6 的名字来源版本挡住（晚到的 rev=5 旧名不能回退刚收下的名字）。
        val memberRenamed = SpaceDocMerge.renameDevice(doc(), member, "成员新名")!!
        val ownerBumped = SpaceDocMerge.rename(doc(), owner, "新空间名")!!
        val accepted = SpaceDocMerge.merge(
            ownerBumped, memberRenamed.copy(publisher = member), member, owner, "域主手机", 6000
        )
        val memberAfterOwnerBump = SpaceDocMerge.merge(
            memberRenamed, ownerBumped.copy(publisher = owner), owner, member, "成员新名", 6100
        )
        val afterLateEcho = SpaceDocMerge.merge(
            accepted, memberAfterOwnerBump.copy(publisher = member), member, owner, "域主手机", 6200
        )
        assertEquals("新空间名", afterLateEcho.name)
        assertEquals("成员新名", afterLateEcho.device(member)?.name)
        assertEquals(6L, afterLateEcho.revision)
    }

    @Test
    fun legacy_dev_line_without_nameRev_decodes_conservatively_to_doc_revision_and_roundTrips() {
        val renamed = SpaceDocMerge.renameDeviceByOwner(doc(), owner, member, "新格式新名")!!
        // 模拟升级前旧客户端写出的 dev= 行（没有第 6 列 nameRev）。
        val oldWire = SpaceDocCodec.encode(renamed).lineSequence().joinToString("\n") { line ->
            // 3.22.4 起 dev= 末尾多了「全天能力」列；旧线格式是前 5 列（没有 nameRev 也没有能力列）。
            if (line.startsWith("dev=")) line.split('\t').take(5).joinToString("\t") else line
        }
        val decoded = SpaceDocCodec.decode(oldWire)
        assertNotNull(decoded)
        assertEquals("旧文档无 nameRev 时按当前 revision 保守兜底", 5L, decoded!!.device(member)?.nameRev)
        assertEquals("新格式编解码保留 nameRev", decoded.device(member)?.nameRev, SpaceDocCodec.decode(SpaceDocCodec.encode(decoded))?.device(member)?.nameRev)
        // 升级后：成员改名前（rev=4，旧格式）的回声仍不能把域主新名盖回去。
        val oldEcho = SpaceDocCodec.encode(doc().copy(publisher = member)).lineSequence().joinToString("\n") { line ->
            if (line.startsWith("dev=")) line.split('\t').take(5).joinToString("\t") else line
        }
        val merged = SpaceDocMerge.merge(decoded, SpaceDocCodec.decode(oldEcho), member, owner, "域主手机", 7000)
        assertEquals("新格式新名", merged.device(member)?.name)
        assertEquals(5L, merged.revision)
    }

    @Test
    fun sameNameBackfill_afterOwnerUnrelatedBump_doesNotRaiseNameRev_orBlockMembersNextSameRevisionRename() {
        // 升级后旧 wire 兜底：双方 rev=4，所有设备 nameRev=4。
        val base = doc().copy(devices = doc().devices.map { it.copy(nameRev = 4L) })
        val ownerBumped = SpaceDocMerge.rename(base, owner, "新空间名")!!
        assertEquals(5L, ownerBumped.revision)

        // 成员收到域主 rev=5 文档（本地 rev=5，nameRev 仍为 4），随后自动回补一份同名的 rev=5 快照。
        val memberAfterBump = SpaceDocMerge.merge(
            base, ownerBumped.copy(publisher = owner), owner, member, "未命名设备", 5000
        )
        assertEquals(5L, memberAfterBump.revision)
        assertEquals(4L, memberAfterBump.device(member)?.nameRev)
        val ownerAfterBackfill = SpaceDocMerge.merge(
            ownerBumped, memberAfterBump.copy(publisher = member), member, owner, "域主手机", 5100
        )
        // 同名回补不是改名：不得把 nameRev 4→5、不得把域主文档虚增到 rev=6。
        assertEquals(5L, ownerAfterBackfill.revision)
        assertEquals(4L, ownerAfterBackfill.device(member)?.nameRev)

        // 成员在 rev=5 自改名（nameRev=max(4,5)=5）必须仍被域主接受，并广播 rev=6。
        val memberSelfRenamed = SpaceDocMerge.renameDevice(memberAfterBump, member, "成员下一个新名")!!
        assertEquals(5L, memberSelfRenamed.revision)
        val ownerAfterRename = SpaceDocMerge.merge(
            ownerAfterBackfill, memberSelfRenamed.copy(publisher = member), member, owner, "域主手机", 5200
        )
        assertEquals("成员下一个新名", ownerAfterRename.device(member)?.name)
        assertEquals(6L, ownerAfterRename.revision)
        val memberFinal = SpaceDocMerge.merge(
            memberSelfRenamed, ownerAfterRename.copy(publisher = owner), owner, member, "成员下一个新名", 5300
        )
        assertEquals("成员下一个新名", memberFinal.device(member)?.name)
    }
}
