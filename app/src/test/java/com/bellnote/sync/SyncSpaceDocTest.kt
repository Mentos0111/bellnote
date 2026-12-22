package com.bellnote.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 同步改版（每条勾选 / 名单 / 设备角色 / 空间名 / 旧数据迁移 / 真吊销）的纯规则层单测。
 * 不碰 Android：只测 SpaceDoc / 合并 / 过滤 / 配对码 v3 / 快照 v3。
 */
class SyncSpaceDocTest {

    private fun id(n: Int): String = n.toString(16).padStart(32, '0')
    private val owner = id(1)
    private val admin = id(2)
    private val member = id(3)
    private val pending = id(4)
    private val other = id(5)

    private fun content(title: String, present: Boolean = true): TodoContent =
        TodoContent(title, 1_800_000_000_000L, 60, null, "NONE", present).normalized()

    private fun version(todoId: String, device: String, seq: Long = 1, title: String = "x"): SyncVersion =
        SyncVersion(todoId, device, seq, mapOf(device to seq), content(title))

    private fun sampleDoc(): SpaceDoc = SpaceDoc(
        name = "家里的安排",
        ownerDevice = owner,
        epoch = 2,
        devices = listOf(
            SpaceDevice(owner, "域主手机", SyncRole.OWNER, lastSyncAt = 1000),
            SpaceDevice(admin, "平板", SyncRole.ADMIN, lastSyncAt = 2000),
            SpaceDevice(member, "旧手机", SyncRole.MEMBER),
            SpaceDevice(pending, "新手机", SyncRole.PENDING)
        ),
        events = mapOf(
            id(100) to EventMeta(id(100), member, EventSyncPolicy(true, setOf(owner, admin)), rev = 3, updatedBy = member),
            id(101) to EventMeta(id(101), owner, EventSyncPolicy.LOCAL_ONLY, rev = 1, updatedBy = owner)
        ),
        leftDevices = setOf(other)
    )

    @Test
    fun docCodec_roundTrip_keepsAllFields() {
        val doc = sampleDoc()
        val back = SpaceDocCodec.decode(SpaceDocCodec.encode(doc))
        assertEquals(doc, back)
    }

    @Test
    fun docCodec_rejectsGarbageAndKeepsUnknownLinesTolerant() {
        assertNull(SpaceDocCodec.decode("garbage"))
        assertNull(SpaceDocCodec.decode(null))
        val encoded = SpaceDocCodec.encode(sampleDoc()) + "future=1\n"
        assertNotNull(SpaceDocCodec.decode(encoded))
    }

    @Test
    fun roleOf_ownerAlwaysOwner_andUnknownIsPending() {
        val doc = sampleDoc()
        assertEquals(SyncRole.OWNER, doc.roleOf(owner))
        assertEquals(SyncRole.ADMIN, doc.roleOf(admin))
        assertEquals(SyncRole.MEMBER, doc.roleOf(member))
        assertEquals(SyncRole.PENDING, doc.roleOf(pending))
        assertEquals(SyncRole.PENDING, doc.roleOf(id(999)))
    }

    @Test
    fun assignedDevices_excludesPendingAndLeft_butKeepsOwner() {
        val doc = sampleDoc().copy(devices = sampleDoc().devices + SpaceDevice(other, "退出机", SyncRole.MEMBER))
        val assigned = doc.assignedDevices()
        assertTrue(owner in assigned)
        assertTrue(admin in assigned)
        assertTrue(member in assigned)
        assertFalse(pending in assigned)
        assertFalse(other in assigned)
    }

    @Test
    fun pendingSeesNothing_andCannotCreateOrInvite() {
        val doc = sampleDoc()
        assertFalse(SyncAccessRules.canViewSpaceContent(SyncRole.PENDING))
        assertFalse(SyncAccessRules.canCreateEvent(SyncRole.PENDING))
        assertFalse(SyncAccessRules.canInvite(SyncRole.PENDING))
        assertFalse(SyncAccessRules.canResolveConflict(SyncRole.PENDING))
        assertFalse(SyncAccessRules.canManageDevices(SyncRole.PENDING))
        assertFalse(SyncVisibility.localVisible(doc, id(100), pending))
        assertFalse(SyncVisibility.outgoingVisible(doc, id(100), pending))
        // 已分配角色的成员（在收件名单里）能看到
        assertTrue(SyncVisibility.localVisible(doc, id(100), admin))
        assertTrue(SyncVisibility.localVisible(doc, id(100), owner))
        // 创建者自己永远看得到
        assertTrue(SyncVisibility.localVisible(doc, id(100), member))
    }

    @Test
    fun policyDisabled_outgoingEmpty_creatorRetainsLocal_othersLoseCopy() {
        val doc = sampleDoc()
        // id(101) 由 owner 创建且仅本机（enabled=false）
        assertFalse(SyncVisibility.outgoingVisible(doc, id(101), owner))
        assertTrue(SyncVisibility.localVisible(doc, id(101), owner))
        assertFalse(SyncVisibility.localVisible(doc, id(101), admin))
        assertFalse(SyncVisibility.localVisible(doc, id(101), member))
        val versions = listOf(version(id(101), owner), version(id(100), member))
        assertEquals(listOf(id(100)), SyncVisibility.filterOutgoingVersions(doc, versions, owner).map { it.todoId }.distinct())
        assertEquals(listOf(id(100)), SyncVisibility.filterLocalVersions(doc, versions, admin).map { it.todoId }.distinct())
        assertEquals(listOf(id(100), id(101)).sorted(), SyncVisibility.filterLocalVersions(doc, versions, owner).map { it.todoId }.distinct().sorted())
    }

    @Test
    fun targets_onlyListedDevicesReceive_newlyAddedGetsIt_removedLosesIt() {
        val doc = sampleDoc()
        // id(100) targets = {owner, admin}，创建者 member 永远在
        val t = id(100)
        assertTrue(SyncVisibility.localVisible(doc, t, admin))
        assertFalse("不在名单的 pending 看不到", SyncVisibility.localVisible(doc, t, pending))
        assertTrue("创建者永远看得到", SyncVisibility.localVisible(doc, t, member))
        // 把 member 自己加入到名单（模拟管理员改名单）→ 另一个成员设备可见
        val otherMember = id(6)
        val wider = doc.copy(
            devices = doc.devices + SpaceDevice(otherMember, "另一台", SyncRole.MEMBER),
            events = doc.events + (t to doc.events.getValue(t).copy(
                policy = EventSyncPolicy(true, setOf(owner, admin, otherMember)), rev = 4, updatedBy = owner
            ))
        )
        assertTrue(SyncVisibility.localVisible(wider, t, otherMember))
    }

    @Test
    fun recipients_alwaysIncludeCreator_andExcludePending() {
        val doc = sampleDoc()
        val policy = EventSyncPolicy(true, setOf(admin))
        val r = SyncAccessRules.recipients(policy, doc.assignedDevices(), member)
        assertTrue(admin in r)
        assertTrue(member in r)
        assertFalse(pending in r)
        assertFalse(owner in r)
        // 取消勾选：空
        assertTrue(SyncAccessRules.recipients(EventSyncPolicy.LOCAL_ONLY, doc.assignedDevices(), member).isEmpty())
    }

    @Test
    fun merge_roleChangesOnlyFromOwner_orTransferAnnouncement() {
        val base = sampleDoc()
        // 成员伪造「把自己升为管理者」的文档 → 被忽略
        val forged = base.copy(
            name = "被成员改名",
            devices = base.devices.map { if (it.deviceId == member) it.copy(role = SyncRole.ADMIN, name = "改名了") else it },
            publisher = member
        )
        val merged = SpaceDocMerge.merge(base, forged, member, owner, "域主手机", 5000)
        assertEquals("成员不能改空间名", base.name, merged.name)
        assertEquals("成员不能给自己升角色", SyncRole.MEMBER, merged.roleOf(member))
        assertEquals("成员可以改自己的名字", "改名了", merged.device(member)?.name)
        assertEquals(SyncRole.ADMIN, merged.roleOf(admin))
        // 域主正式修改 → 生效
        val fromOwner = base.copy(
            name = "新名字",
            devices = base.devices.map { if (it.deviceId == member) it.copy(role = SyncRole.ADMIN) else it },
            publisher = owner
        )
        val m2 = SpaceDocMerge.merge(base, fromOwner, owner, owner, "域主手机", 5000)
        assertEquals("新名字", m2.name)
        assertEquals(SyncRole.ADMIN, m2.roleOf(member))
    }

    @Test
    fun merge_unknownDeviceIsPending_notAutoAdmin() {
        val base = sampleDoc()
        val stranger = id(77)
        val incoming = base.copy(
            devices = base.devices + SpaceDevice(stranger, "陌生手机", SyncRole.ADMIN),
            publisher = member
        )
        val merged = SpaceDocMerge.merge(base, incoming, member, owner, "域主手机", 5000)
        assertEquals(SyncRole.PENDING, merged.roleOf(stranger))
        // 域主发布时带进来的新设备按域主给的 role
        val fromOwner = incoming.copy(publisher = owner)
        val m2 = SpaceDocMerge.merge(base, fromOwner, owner, owner, "域主手机", 5000)
        assertEquals(SyncRole.ADMIN, m2.roleOf(stranger))
    }

    @Test
    fun merge_eventPolicyTakesHigherRev_andTieBreaksDeterministically() {
        val base = sampleDoc()
        val t = id(100)
        val inc = base.copy(
            events = base.events + (t to EventMeta(t, member, EventSyncPolicy(true, null), rev = 5, updatedBy = admin)),
            publisher = admin
        )
        val merged = SpaceDocMerge.merge(base, inc, admin, owner, "域主手机", 5000)
        assertEquals(5L, merged.events.getValue(t).rev)
        assertNull(merged.events.getValue(t).policy.targets)
        assertEquals(member, merged.events.getValue(t).creatorDevice)
        // 同一 rev 不同 updatedBy：两边按字典序取大的，结果一致
        val a = base.copy(events = base.events + (t to EventMeta(t, member, EventSyncPolicy(true, setOf(admin)), rev = 5, updatedBy = "a")))
        val b = base.copy(events = base.events + (t to EventMeta(t, member, EventSyncPolicy(true, setOf(owner)), rev = 5, updatedBy = "b")))
        val ab = SpaceDocMerge.merge(a, b.copy(publisher = "b"), "b", owner, "域主手机", 5000)
        val ba = SpaceDocMerge.merge(b, a.copy(publisher = "a"), "a", owner, "域主手机", 5000)
        assertEquals(ab.events.getValue(t).policy, ba.events.getValue(t).policy)
    }

    @Test
    fun withEventPolicy_incrementsRev_keepsCreator() {
        val base = sampleDoc()
        val t = id(100)
        val next = SpaceDocMerge.withEventPolicy(base, t, owner, EventSyncPolicy.LOCAL_ONLY, admin)
        val m = next.events.getValue(t)
        assertEquals(4L, m.rev)
        assertEquals(member, m.creatorDevice)
        assertFalse(m.policy.enabled)
        assertEquals(admin, m.updatedBy)
        // 新事项（没有元数据）：创建者=传进来的创建者，默认不勾
        val fresh = SpaceDocMerge.withEventPolicy(base, id(200), other, EventSyncPolicy.LOCAL_ONLY, other)
        assertEquals(other, fresh.events.getValue(id(200)).creatorDevice)
        assertEquals(1L, fresh.events.getValue(id(200)).rev)
    }

    @Test
    fun legacySeed_tieBreaksToSmallerDeviceId_andLoserBecomesMember() {
        val a = SpaceDocMerge.legacySeed(member, "老手机A", 1000)
        val b = SpaceDocMerge.legacySeed(owner, "老手机B", 1000)
        assertEquals(SyncRole.OWNER, a.roleOf(member))
        // 双向合并结果一致：域主 = 设备号小的 owner
        val ab = SpaceDocMerge.merge(a, b.copy(publisher = owner), owner, member, "老手机A", 2000)
        val ba = SpaceDocMerge.merge(b, a.copy(publisher = member), member, owner, "老手机B", 2000)
        assertEquals(owner, ab.ownerDevice)
        assertEquals(owner, ba.ownerDevice)
        assertEquals(SyncRole.MEMBER, ab.roleOf(member))
        assertEquals(SyncRole.MEMBER, ba.roleOf(member))
        assertEquals(SyncSpaceName.DEFAULT_OLD_SPACE, ab.name)
    }

    @Test
    fun legacyAutoCheck_enablesAllDevices_withOwnerAsCreator() {
        val seed = SpaceDocMerge.legacySeed(owner, "域主", 1000)
        val doc = SpaceDocMerge.legacyAutoCheck(seed, listOf(id(100), id(101)))
        for (t in listOf(id(100), id(101))) {
            val m = doc.events.getValue(t)
            assertTrue(m.policy.enabled)
            assertNull(m.policy.targets)
            assertEquals(owner, m.creatorDevice)
            assertEquals(0L, m.rev)
        }
        // 幂等：已有元数据的（被取消勾选的）不会被重新自动勾上
        val off = doc.copy(events = doc.events + (id(101) to doc.events.getValue(id(101)).copy(
            policy = EventSyncPolicy.LOCAL_ONLY, rev = 2, updatedBy = owner
        )))
        val again = SpaceDocMerge.legacyAutoCheck(off, listOf(id(100), id(101)))
        assertFalse(again.events.getValue(id(101)).policy.enabled)
    }

    @Test
    fun prepare_legacySnapshotWithoutDoc_autoChecksAndFiltersForLocalRole() {
        val vs = listOf(version(id(100), owner, title = "老事项"))
        val seed = SpaceDocMerge.legacyAutoCheck(SpaceDocMerge.legacySeed(owner, "域主", 1), listOf(id(100)))
        // 一个老成员设备（已分配 MEMBER）收到老快照（无文档）：自动已勾选、名单全部设备 → 可见
        val memberDoc = sampleDoc().copy(
            events = emptyMap(), devices = listOf(
                SpaceDevice(owner, "域主", SyncRole.OWNER),
                SpaceDevice(member, "老手机", SyncRole.MEMBER, viaLegacy = true)
            )
        )
        val r = SyncDocMergeEngine.prepare(memberDoc, emptyList(), vs, null, "", member, "老手机", 5000)
        assertTrue(r.doc.events.getValue(id(100)).policy.enabled)
        assertNull(r.doc.events.getValue(id(100)).policy.targets)
        assertEquals(owner, r.doc.events.getValue(id(100)).creatorDevice)
        assertEquals(1, r.incomingVersions.size)
        // 待分配设备收到同一个老快照：什么都看不到
        val pendingDoc = memberDoc.copy(events = emptyMap(), devices = memberDoc.devices + SpaceDevice(pending, "新机", SyncRole.PENDING))
        val r2 = SyncDocMergeEngine.prepare(pendingDoc, emptyList(), vs, null, "", pending, "新机", 5000)
        assertTrue(r2.incomingVersions.isEmpty())
        // seed 仅用于消掉未用变量告警
        assertEquals(owner, seed.ownerDevice)
    }

    @Test
    fun prepare_newSnapshot_doesNotAutoCheckExplicitlyDisabledPolicy() {
        val t = id(100)
        val doc = sampleDoc().copy(events = mapOf(t to EventMeta(t, member, EventSyncPolicy.LOCAL_ONLY, rev = 9, updatedBy = member)))
        // 创建者本机有一版本（取消勾选后留在本机），但发出文档显式 enabled=false
        val local = listOf(version(t, member))
        val r = SyncDocMergeEngine.prepare(doc, local, emptyList(), doc.copy(publisher = member), member, member, "旧手机", 5000)
        assertFalse("显式不勾不会被老数据迁移重新勾上", r.doc.events.getValue(t).policy.enabled)
        assertTrue("创建者本机保留", r.localVersions.any { it.todoId == t })
        // 收到方（管理员）看不到这条了 → 副本要删
        val adminDoc = doc.copy(devices = doc.devices, publisher = member)
        val r2 = SyncDocMergeEngine.prepare(adminDoc, listOf(version(t, member)), emptyList(), doc.copy(publisher = member), member, admin, "平板", 5000)
        assertTrue(r2.localVersions.isEmpty())
    }

    @Test
    fun pairCode_v3_carriesSpaceNameOwnerEpoch_andLegacyCodesStillDecode() {
        val v1 = SpaceDocTestSupport.legacyV1Space()
        assertEquals(SyncScope.BELLNOTE, PairCode.decode(PairCode.encode(v1)).scope)
        assertNull("旧码没有空间名", PairCode.decode(PairCode.encode(v1)).spaceName)
        val v2 = v1.copy(scope = SyncScope.ALL_CALENDAR)
        assertEquals(SyncScope.ALL_CALENDAR, PairCode.decode(PairCode.encode(v2)).scope)
        val v3 = v1.copy(spaceName = "家里的安排", ownerDevice = owner, epoch = 0, scope = SyncScope.ALL_CALENDAR)
        val encoded = PairCode.encode(v3)
        val back = PairCode.decode(encoded)
        assertEquals("家里的安排", back.spaceName)
        assertEquals(owner, back.ownerDevice)
        assertEquals(0, back.epoch)
        assertEquals(v3.spaceId, back.spaceId)
        assertEquals(v3.keyBytes().toList(), back.keyBytes().toList())
        // 空间名非法 → 拒绝
        try {
            PairCode.encode(v3.copy(spaceName = "   "))
            throw AssertionError("should reject blank name")
        } catch (e: SyncFormatException) {
            assertEquals("bad-space-name", e.code)
        }
    }

    @Test
    fun pairCode_rotate_changesKeyAndTopicAndEpoch_keepsSpaceIdAndName() {
        val v3 = SpaceDocTestSupport.legacyV1Space().copy(spaceName = "家", ownerDevice = owner, epoch = 1)
        val rotated = PairCode.rotate(v3)
        assertEquals(v3.spaceId, rotated.spaceId)
        assertEquals(v3.spaceName, rotated.spaceName)
        assertEquals(v3.ownerDevice, rotated.ownerDevice)
        assertEquals(2, rotated.epoch)
        assertNotEquals(v3.topic, rotated.topic)
        assertFalse(v3.keyBytes().contentEquals(rotated.keyBytes()))
        // 旧码解不开新钥匙：用旧钥匙解新密文必须失败
        val plain = "hello".toByteArray()
        val cipher = SyncCrypto.encrypt(plain, rotated.keyBytes())
        try {
            SyncCrypto.decrypt(cipher, v3.keyBytes())
            throw AssertionError("old key must not decrypt new content")
        } catch (e: SyncFormatException) {
            assertEquals("bad-key-or-tampered", e.code)
        }
    }

    @Test
    fun snapshotV3_roundTrip_keepsDoc_andOldFormatStaysV1V2() {
        val doc = sampleDoc()
        val versions = listOf(version(id(100), member))
        val plain = SyncSnapshot.encode(versions)
        assertEquals("无文档纯 Bellnote 仍 v1", 1, SyncSnapshot.formatVersionOf(plain))
        val cal = version(id(100), member).let {
            it.copy(content = it.content.copy(kind = TodoContent.KIND_CALENDAR))
        }
        assertEquals(2, SyncSnapshot.formatVersionOf(SyncSnapshot.encode(listOf(cal))))
        val v3 = SyncSnapshot.encode(versions, doc)
        assertEquals(3, SyncSnapshot.formatVersionOf(v3))
        val (backVersions, backDoc) = SyncSnapshot.decodeWithDoc(v3)
        assertEquals(versions.map { it.key }, backVersions.map { it.key })
        assertEquals(doc, backDoc)
        // 旧 decode() 仍能读 v3（拿版本、忽略文档）
        assertEquals(1, SyncSnapshot.decode(v3).size)
        // 旧 v1 快照没有文档
        assertNull(SyncSnapshot.decodeWithDoc(plain).second)
    }

    @Test
    fun transferOwner_andAssignRole_onlyOwnerCan_andOldOwnerBecomesAdmin() {
        val doc = sampleDoc()
        assertNull(SpaceDocMerge.assignRole(doc, member, pending, SyncRole.MEMBER))
        assertNull("不能直接分配域主", SpaceDocMerge.assignRole(doc, owner, pending, SyncRole.OWNER))
        val assigned = SpaceDocMerge.assignRole(doc, owner, pending, SyncRole.MEMBER)
        assertNotNull(assigned)
        assertEquals(SyncRole.MEMBER, assigned!!.roleOf(pending))
        assertNull(SpaceDocMerge.transferOwner(doc, admin, pending))
        val transferred = SpaceDocMerge.transferOwner(doc, owner, admin)
        assertNotNull(transferred)
        assertEquals(admin, transferred!!.ownerDevice)
        assertEquals(SyncRole.ADMIN, transferred.roleOf(owner))
        assertEquals(SyncRole.OWNER, transferred.roleOf(admin))
        // 老域主不再是域主后不能改空间名
        assertNull(SpaceDocMerge.rename(transferred, owner, "再来"))
        assertNotNull(SpaceDocMerge.rename(transferred, admin, "新空间名"))
    }

    @Test
    fun rotate_removesDevice_marksCreatorLeft_keepsCreatorNameForAttribution() {
        val doc = sampleDoc()
        assertNull("非域主不能换锁", SpaceDocMerge.rotate(doc, member, setOf(pending)))
        val removed = member
        val next = SpaceDocMerge.rotate(doc, owner, setOf(removed))
        assertNotNull(next)
        assertNull(next!!.device(removed))
        assertEquals(3, next.epoch)
        assertTrue(next.leftDevices.none { it == removed })
        // 被移出设备创建的事项：创建者仍记在它名下，但 creatorLeft=true，域主/管理者可彻底删除
        val t = id(100)
        assertEquals(removed, next.events.getValue(t).creatorDevice)
        assertTrue(next.events.getValue(t).creatorLeft)
        assertTrue(SyncVisibility.canDeleteEverywhere(next, t, owner))
        assertTrue(SyncVisibility.canDeleteEverywhere(next, t, admin))
        assertFalse(SyncVisibility.canDeleteEverywhere(doc, t, owner))
        assertTrue(SyncVisibility.localVisible(next, t, admin))
        assertFalse("被移出的设备不在收件名单里了（新文档看不到它）", removed in next.assignedDevices())
    }

    @Test
    fun renameSpace_validateLengthAndOnlyOwner() {
        val doc = sampleDoc()
        assertNull(SyncSpaceName.valid(""))
        assertNull(SyncSpaceName.valid("   "))
        assertNull(SyncSpaceName.valid("一".repeat(21)))
        assertEquals("一".repeat(20), SyncSpaceName.valid("一".repeat(20)))
        assertNull(SpaceDocMerge.rename(doc, member, "我的"))
        assertEquals("一二三", SpaceDocMerge.rename(doc, owner, "  一二三  ")?.name)
        assertNull(SpaceDocMerge.renameDevice(doc, member, "超".repeat(25)))
        assertEquals("新手机名", SpaceDocMerge.renameDevice(doc, member, " 新手机名 ")?.device(member)?.name)
    }

    @Test
    fun duplicateSpaceNames_getShortNumberSuffix() {
        assertEquals(listOf("家（1）", "家（2）", "单位"), SyncSpaceName.labels(listOf("家", "家", "单位")))
    }

    @Test
    fun leftDeviceAnnouncement_isRecorded_andOwnerCanRotateThemOut() {
        val doc = sampleDoc().copy(events = emptyMap())
        val left = doc.copy(leftDevices = doc.leftDevices + admin, publisher = admin)
        val merged = SpaceDocMerge.merge(doc, left, admin, owner, "域主手机", 5000)
        assertTrue(admin in merged.leftDevices)
        assertFalse(admin in merged.assignedDevices())
        val rotated = SpaceDocMerge.rotateAll(merged, owner, merged.leftDevices)
        assertNotNull(rotated)
        assertNull(rotated!!.device(admin))
        assertTrue(rotated.leftDevices.isEmpty())
        assertEquals(doc.epoch + 1, rotated.epoch) // sampleDoc epoch=2
    }

    @Test
    fun 审查B1_待分配的原创建者离线改自己事项_重连后版本被拒() {
        val t = id(100)
        val base = sampleDoc()
        val demoted = base.copy(
            devices = base.devices.map { if (it.deviceId == member) it.copy(role = SyncRole.PENDING) else it },
            events = mapOf(t to EventMeta(t, member, EventSyncPolicy.ALL_DEVICES, rev = 2, updatedBy = owner))
        )
        val v = version(t, member, seq = 2)
        assertFalse("待分配设备的版本不能因创建者身份被放行", SyncDocMergeEngine.authorAllowed(demoted, v))
        val r = SyncDocMergeEngine.prepare(
            demoted, emptyList(), listOf(v), demoted.copy(publisher = member),
            member, owner, "域主手机", 5000
        )
        assertEquals(1, r.rejectedUnauthorized)
        assertTrue(r.incomingVersions.isEmpty())
    }

    @Test
    fun 审查B1_离场创建者重加入成成员_也不能再改自己旧事项() {
        val t = id(100)
        val base = sampleDoc()
        val left = base.copy(
            events = mapOf(t to EventMeta(t, member, EventSyncPolicy.ALL_DEVICES, creatorLeft = true, rev = 2, updatedBy = owner))
        )
        val v = version(t, member, seq = 2)
        assertFalse(SyncDocMergeEngine.authorAllowed(left, v))
        // 域主/管理者仍可改（接管）
        assertTrue(SyncDocMergeEngine.authorAllowed(left, version(t, owner, seq = 3)))
        assertTrue(SyncDocMergeEngine.authorAllowed(left, version(t, admin, seq = 3)))
    }

    @Test
    fun 审查B3_老空间首次合并后legacyClaim清除_成员新建事项creator不被改成域主() {
        val seedA = SpaceDocMerge.legacySeed(owner, "老手机A", 1000)
        val seedB = SpaceDocMerge.legacySeed(member, "老手机B", 1000)
        // 双方第一次相遇：设备号小的 owner(1) 当域主，合并结果不再保留临时 claim
        val aDoc = SpaceDocMerge.merge(seedA, seedB.copy(publisher = member), member, owner, "老手机A", 2000)
        val bDoc = SpaceDocMerge.merge(seedB, seedA.copy(publisher = owner), owner, member, "老手机B", 2000)
        assertEquals(owner, aDoc.ownerDevice)
        assertEquals(owner, bDoc.ownerDevice)
        assertFalse("老空间合并一次后不再保留临时域主主张", aDoc.legacyClaim)
        assertFalse("老空间合并一次后不再保留临时域主主张", bDoc.legacyClaim)
        assertEquals(SyncRole.MEMBER, bDoc.roleOf(member))

        // 老成员在自己的稳定文档里新建并勾选一条事项：creator 必须是该成员、rev>=1
        val tNew = id(100)
        val bWithNew = bDoc.copy(
            events = mapOf(tNew to EventMeta(tNew, member, EventSyncPolicy.ALL_DEVICES, rev = 1, updatedBy = member)),
            publisher = member
        )
        // 域主收到该成员的新事项：版本被接受、creator 保持成员，不会被归一成域主
        val r = SyncDocMergeEngine.prepare(
            aDoc, emptyList(), listOf(version(tNew, member, seq = 2)),
            bWithNew, member, owner, "老手机A", 5000
        )
        assertEquals(member, r.doc.events.getValue(tNew).creatorDevice)
        assertEquals(1, r.incomingVersions.size)
        assertEquals(0, r.rejectedUnauthorized)
        assertFalse(r.doc.legacyClaim)
        // 成员自己收到回包后仍能改自己新事项
        assertTrue(SyncVisibility.canEditEvent(r.doc, tNew, member))
    }

    @Test
    fun 审查B1R_管理员任内改删成员事项的合法历史版本_降级后不被过滤掉() {
        val t = id(100)
        val base = sampleDoc()
        // 管理员在任内改了成员创建的事项（版本作者=admin），并删除过（墓碑版本作者=admin）
        val editV = version(t, admin, seq = 5, title = "管理员改后的标题")
        val delV = version(t, admin, seq = 6, title = "管理员删除的墓碑").copy(
            content = TodoContent.TOMBSTONE.copy(title = content("管理员删除的墓碑").title)
        )
        // 之后域主把 admin 降为成员：降级水位 = 降级时该设备已写到的最大 seq(6)
        val withEvent = base.copy(
            events = mapOf(t to EventMeta(t, member, EventSyncPolicy.ALL_DEVICES, rev = 3, updatedBy = owner))
        )
        val demoted = SpaceDocMerge.assignRole(withEvent, owner, admin, SyncRole.MEMBER, maxSeqForDevice = 6)!!
        assertEquals(6L, demoted.roleSeqCaps[admin])
        // 水位内 seq5（编辑）与 seq6（删除墓碑）是降级前合法历史：按水位放行
        assertTrue(SyncDocMergeEngine.authorAllowed(demoted, editV))
        assertTrue(SyncDocMergeEngine.authorAllowed(demoted, delV))
        // 已在本机历史里的版本必须保留，不能被降级擦掉（否则修改回滚/删除墓碑被擦导致复活）
        val r = SyncDocMergeEngine.prepare(
            demoted, listOf(editV, delV), emptyList(), demoted.copy(publisher = owner),
            owner, owner, "域主手机", 5000
        )
        assertEquals(0, r.rejectedUnauthorized)
        assertTrue(r.localVersions.any { it.key == editV.key })
        assertTrue(r.localVersions.any { it.key == delV.key })
        // 新加入/离线后回来的设备 localVersions 为空：也按权威水位接受这些修改与删除墓碑
        assertEquals(0, r.rejectedUnauthorized)
        val fresh = SyncDocMergeEngine.prepare(
            demoted, emptyList(), listOf(editV, delV), demoted.copy(publisher = owner),
            owner, admin, "新平板", 5000
        )
        assertEquals("新设备也必须接受降级前合法历史", 0, fresh.rejectedUnauthorized)
        assertTrue("编辑版本要接受", fresh.incomingVersions.any { it.key == editV.key })
        assertTrue("删除墓碑要接受，不能因被拒而复活的旧版本", fresh.incomingVersions.any { it.key == delV.key })
        // 降级之后新写、seq 超过水位的越权版本仍要拒（管理者身份已失效）
        val newBad = version(t, admin, seq = 7, title = "降级后离线乱改")
        assertFalse(SyncDocMergeEngine.authorAllowed(demoted, newBad))
        val r3 = SyncDocMergeEngine.prepare(
            demoted, listOf(editV), listOf(newBad), demoted.copy(publisher = admin),
            admin, owner, "域主手机", 5000
        )
        assertEquals(1, r3.rejectedUnauthorized)
        assertTrue(r3.incomingVersions.none { it.key == newBad.key })
    }

    @Test
    fun 审查B1R_离任移出也写水位_新设备接受离任者历史编辑与删除墓碑() {
        val t = id(100)
        val base = sampleDoc().copy(
            events = mapOf(t to EventMeta(t, member, EventSyncPolicy.ALL_DEVICES, rev = 3, updatedBy = owner))
        )
        val editV = version(t, admin, seq = 5, title = "离任管理者改的标题")
        val delV = version(t, admin, seq = 6, title = "离任管理者删除墓碑").copy(
            content = TodoContent.TOMBSTONE.copy(title = content("离任管理者删除墓碑").title)
        )
        val rotated = SpaceDocMerge.rotate(base, owner, setOf(admin), mapOf(admin to 6L))
        assertNotNull(rotated)
        assertEquals(6L, rotated!!.roleSeqCaps[admin])
        assertTrue(SyncDocMergeEngine.authorAllowed(rotated, editV))
        assertTrue(SyncDocMergeEngine.authorAllowed(rotated, delV))
        val newBad = version(t, admin, seq = 7, title = "被移出后继续乱改")
        assertFalse(SyncDocMergeEngine.authorAllowed(rotated, newBad))
        // 新设备（localVersions 为空）收到域主完整快照：必须接受离任者的历史编辑与删除墓碑，不能复活旧事项
        val freshDevice = id(6)
        val rotatedForFresh = rotated.copy(
            devices = rotated.devices + SpaceDevice(freshDevice, "新手机", SyncRole.MEMBER),
            revision = rotated.revision + 1
        )
        val fresh = SyncDocMergeEngine.prepare(
            rotatedForFresh, emptyList(), listOf(editV, delV), rotatedForFresh.copy(publisher = owner),
            owner, freshDevice, "新手机", 5000
        )
        assertEquals(0, fresh.rejectedUnauthorized)
        assertTrue(fresh.incomingVersions.any { it.key == editV.key })
        assertTrue(fresh.incomingVersions.any { it.key == delV.key })
        // 成员被降为待分配（不再能改自己事项）也要写水位
        val demotedOwn = SpaceDocMerge.assignRole(base, owner, member, SyncRole.PENDING, maxSeqForDevice = 9L)
        assertNotNull(demotedOwn)
        assertEquals(9L, demotedOwn!!.roleSeqCaps[member])
    }

    @Test
    fun 审查B1R_旧空间迁移给老设备写水位_新设备收旧成员编辑与删除墓碑不复活() {
        val seedA = SpaceDocMerge.legacySeed(owner, "老手机A", 1000)
        val seedB = SpaceDocMerge.legacySeed(member, "老手机B", 1000)
        val aDoc = SpaceDocMerge.merge(seedA, seedB.copy(publisher = member), member, owner, "老手机A", 2000)
        val bDoc = SpaceDocMerge.merge(seedB, seedA.copy(publisher = owner), owner, member, "老手机B", 2000)
        assertTrue(bDoc.devices.first { it.deviceId == member }.viaLegacy)
        val t = id(100)
        val editV = version(t, member, seq = 5, title = "老成员升级前改的标题")
        val delV = version(t, member, seq = 6, title = "老成员升级前删除墓碑").copy(
            content = TodoContent.TOMBSTONE.copy(title = content("老成员升级前删除墓碑").title)
        )
        // 域主收到老成员的两条历史版本（升级前合法、无角色门槛）：首次迁移记下老成员水位 6
        val migrated = SyncDocMergeEngine.prepare(
            aDoc, emptyList(), listOf(editV, delV), bDoc.copy(publisher = member),
            member, owner, "老手机A", 5000
        )
        assertEquals(6L, migrated.doc.roleSeqCaps[member])
        assertEquals(2, migrated.incomingVersions.size)
        // 新设备 D（localVersions 为空、非 legacyClaim）加入后收到域主完整快照：编辑与墓碑都按水位接受，不复活
        val fresh = id(6)
        val ownerDoc = migrated.doc.copy(
            devices = migrated.doc.devices + SpaceDevice(fresh, "新手机", SyncRole.MEMBER),
            revision = migrated.doc.revision + 1
        )
        val r = SyncDocMergeEngine.prepare(
            ownerDoc, emptyList(), listOf(editV, delV), ownerDoc.copy(publisher = owner),
            owner, fresh, "新手机", 6000
        )
        assertEquals(0, r.rejectedUnauthorized)
        assertTrue(r.incomingVersions.any { it.key == editV.key })
        assertTrue(r.incomingVersions.any { it.key == delV.key })
        // 迁移完成后老成员再新写的越权版本（seq>6、改的不是自己创建的事项）仍拒绝
        val newBad = version(id(101), member, seq = 7, title = "迁移后越权新写")
        val r2 = SyncDocMergeEngine.prepare(
            migrated.doc, emptyList(), listOf(newBad), migrated.doc.copy(publisher = member),
            member, owner, "老手机A", 7000
        )
        assertTrue(r2.incomingVersions.none { it.key == newBad.key })
    }

    @Test
    fun 审查B1R_旧快照入口_未升级老成员的历史编辑与删除墓碑也按水位接受() {
        val c = id(7)
        val seedA = SpaceDocMerge.legacySeed(owner, "老手机A", 1000)
        val seedB = SpaceDocMerge.legacySeed(member, "老手机B", 1000)
        val aDoc = SpaceDocMerge.merge(seedA, seedB.copy(publisher = member), member, owner, "老手机A", 2000)
        val tEdit = id(102)
        val tDel = id(103)
        val editV = version(tEdit, c, seq = 9, title = "老成员C升级前改的标题")
        val delV = version(tDel, c, seq = 8, title = "老成员C升级前删除墓碑").copy(
            content = TodoContent.TOMBSTONE.copy(title = content("老成员C升级前删除墓碑").title)
        )
        // C 一直没升级、只发 v1/v2 无文档旧快照：迁移窗口内登记为 viaLegacy 成员并写水位
        val r = SyncDocMergeEngine.prepare(aDoc, emptyList(), listOf(editV, delV), null, "", owner, "老手机A", 5000)
        assertEquals(0, r.rejectedUnauthorized)
        assertTrue(r.incomingVersions.any { it.key == editV.key })
        assertTrue(r.incomingVersions.any { it.key == delV.key })
        val added = r.doc.device(c)
        assertNotNull(added)
        assertEquals(SyncRole.MEMBER, added!!.role)
        assertTrue(added.viaLegacy)
        assertEquals(9L, r.doc.roleSeqCaps[c])
        // 新设备 D 收到迁移后的完整快照：C 的编辑与墓碑同样接受
        val fresh = id(6)
        val ownerDoc = r.doc.copy(
            devices = r.doc.devices + SpaceDevice(fresh, "新手机", SyncRole.MEMBER),
            revision = r.doc.revision + 1
        )
        val r2 = SyncDocMergeEngine.prepare(
            ownerDoc, emptyList(), listOf(editV, delV), ownerDoc.copy(publisher = owner),
            owner, fresh, "新手机", 6000
        )
        assertEquals(0, r2.rejectedUnauthorized)
        assertTrue(r2.incomingVersions.any { it.key == editV.key })
        assertTrue(r2.incomingVersions.any { it.key == delV.key })
    }

    @Test
    fun 审查B1R_新设备抢先发v3文档_不得清掉旧空间viaLegacy与水位() {
        val fresh = id(6)
        val seedO = SpaceDocMerge.legacySeed(owner, "老手机O", 1000)
        val dDoc = SpaceDoc(
            name = "我的空间", ownerDevice = owner, epoch = 0, legacyClaim = false,
            devices = listOf(SpaceDevice(fresh, "新手机", SyncRole.PENDING)),
            publisher = fresh
        )
        // 新设备 D 用旧空间的 v3 码加入后先发来稳定空文档（rev=0）——不能触发 migrationAdopt
        val merged = SpaceDocMerge.merge(seedO, dDoc, fresh, owner, "老手机O", 2000)
        assertEquals(owner, merged.ownerDevice)
        assertTrue(merged.device(owner)!!.viaLegacy)
        assertEquals(SyncRole.PENDING, merged.device(fresh)!!.role)
        // 老成员 B 的旧快照仍被接受，并登记 viaLegacy+水位
        val oldV = version(id(104), member, seq = 4, title = "B 升级前的旧编辑")
        val r = SyncDocMergeEngine.prepare(merged, emptyList(), listOf(oldV), null, "", owner, "老手机O", 3000)
        assertEquals(0, r.rejectedUnauthorized)
        assertTrue(r.incomingVersions.any { it.key == oldV.key })
        assertTrue(r.doc.device(member)!!.viaLegacy)
        assertEquals(4L, r.doc.roleSeqCaps[member])
    }

    @Test
    fun 审查B1R7_晚升级老成员先收到非域主稳定文档_保留claim_收到域主文档后仍能采纳() {
        val m = admin
        val seedB = SpaceDocMerge.legacySeed(member, "晚升级B", 1000)
        // 非域主 M 转发域主的稳定文档（owner=O、publisher=M、rev=3）
        val stableFromM = SpaceDoc(
            name = "空间", ownerDevice = owner, epoch = 0, legacyClaim = false, revision = 3,
            devices = listOf(
                SpaceDevice(owner, "O", SyncRole.OWNER),
                SpaceDevice(m, "M", SyncRole.MEMBER)
            ),
            publisher = m
        )
        val afterM = SpaceDocMerge.merge(seedB, stableFromM, m, member, "晚升级B", 2000)
        assertEquals("非域主文档不能把 B 锁成域主", member, afterM.ownerDevice)
        assertTrue("非域主文档不能清掉临时域主主张", afterM.legacyClaim)
        // 真域主 O 的文档随后到达（rev=4）：仍能采纳，owner 变成 O
        val ownerDoc = stableFromM.copy(
            revision = 4, publisher = owner,
            devices = listOf(
                SpaceDevice(owner, "O", SyncRole.OWNER),
                SpaceDevice(m, "M", SyncRole.MEMBER),
                SpaceDevice(member, "晚升级B", SyncRole.MEMBER, viaLegacy = true)
            )
        )
        val afterO = SpaceDocMerge.merge(afterM, ownerDoc, owner, member, "晚升级B", 3000)
        assertEquals(owner, afterO.ownerDevice)
        assertFalse(afterO.legacyClaim)
    }

    @Test
    fun 审查B1R7_离线导出文档带publisher_晚升级收到域主导出包可采纳() {
        val seedB = SpaceDocMerge.legacySeed(member, "晚升级B", 1000)
        // exportPackage 现在会给导出文档 copy(publisher = deviceId)；这里模拟这份离线包
        val exported = SpaceDoc(
            name = "空间", ownerDevice = owner, epoch = 0, legacyClaim = false, revision = 2,
            devices = listOf(SpaceDevice(owner, "O", SyncRole.OWNER)),
            publisher = owner
        )
        val after = SpaceDocMerge.merge(seedB, exported, owner, member, "晚升级B", 2000)
        assertEquals(owner, after.ownerDevice)
        assertFalse(after.legacyClaim)
    }

    @Test
    fun 审查B1R8_晚升级先收非域主稳定文档_再与另一老设备并列_不能清claim也不能按minid锁死域主() {
        val c = id(7)
        val seedB = SpaceDocMerge.legacySeed(member, "晚升级B", 1000)
        val stableFromM = SpaceDoc(
            name = "空间", ownerDevice = owner, epoch = 0, legacyClaim = false, revision = 3,
            devices = listOf(
                SpaceDevice(owner, "O", SyncRole.OWNER),
                SpaceDevice(admin, "M", SyncRole.MEMBER)
            ),
            publisher = admin
        )
        val afterM = SpaceDocMerge.merge(seedB, stableFromM, admin, member, "晚升级B", 2000)
        assertTrue(afterM.legacyClaim)
        assertEquals(owner, afterM.stableOwner)
        // 真域主 O 文档到达前，又与同样 legacyClaim 的老设备 C 的 seed 合并（bothLegacy）
        val seedC = SpaceDocMerge.legacySeed(c, "老设备C", 1000)
        val afterC = SpaceDocMerge.merge(afterM, seedC.copy(publisher = c), c, member, "晚升级B", 2500)
        assertTrue("已见过稳定域主时 bothLegacy 不能清 claim", afterC.legacyClaim)
        assertEquals("不能用 min-id 把域主锁成 B/C", owner, afterC.ownerDevice)
        assertEquals(owner, afterC.stableOwner)
        // 真域主 O 的文档随后到达：仍能采纳，owner=O，claim 清除
        val ownerDoc = stableFromM.copy(
            revision = 4, publisher = owner,
            devices = listOf(
                SpaceDevice(owner, "O", SyncRole.OWNER),
                SpaceDevice(admin, "M", SyncRole.MEMBER),
                SpaceDevice(member, "晚升级B", SyncRole.MEMBER, viaLegacy = true),
                SpaceDevice(c, "老设备C", SyncRole.MEMBER, viaLegacy = true)
            )
        )
        val afterO = SpaceDocMerge.merge(afterC, ownerDoc, owner, member, "晚升级B", 3000)
        assertEquals(owner, afterO.ownerDevice)
        assertFalse(afterO.legacyClaim)
    }

    @Test
    fun 审查B1R9_晚升级已见转让后新域主_重放旧域主稳定文档不得回退() {
        val newOwner = id(8)
        val seedB = SpaceDocMerge.legacySeed(member, "晚升级B", 1000)
        // B 先收到成员 M 转发的「转让后新域主 N」的稳定文档（rev=1）
        val stableFromM = SpaceDoc(
            name = "空间", ownerDevice = newOwner, epoch = 0, legacyClaim = false, revision = 1,
            devices = listOf(
                SpaceDevice(newOwner, "N", SyncRole.OWNER),
                SpaceDevice(admin, "M", SyncRole.MEMBER)
            ),
            publisher = admin
        )
        val afterM = SpaceDocMerge.merge(seedB, stableFromM, admin, member, "晚升级B", 2000)
        assertTrue(afterM.legacyClaim)
        assertEquals(newOwner, afterM.stableOwner)
        // 重放转让前旧域主 O 的旧稳定文档（rev=0）：不能采纳、不能清 claim/回退 owner
        val oldOwnerDoc = SpaceDoc(
            name = "空间", ownerDevice = owner, epoch = 0, legacyClaim = false, revision = 0,
            devices = listOf(SpaceDevice(owner, "O", SyncRole.OWNER)), publisher = owner
        )
        val afterOld = SpaceDocMerge.merge(afterM, oldOwnerDoc, owner, member, "晚升级B", 2500)
        assertTrue(afterOld.legacyClaim)
        assertEquals(newOwner, afterOld.stableOwner)
        assertEquals(member, afterOld.ownerDevice)
        // 当前域主 N 的 rev=2 文档到达：仍能采纳
        val newOwnerDoc = stableFromM.copy(
            revision = 2, publisher = newOwner,
            devices = stableFromM.devices + SpaceDevice(member, "晚升级B", SyncRole.MEMBER, viaLegacy = true)
        )
        val afterN = SpaceDocMerge.merge(afterOld, newOwnerDoc, newOwner, member, "晚升级B", 3000)
        assertEquals(newOwner, afterN.ownerDevice)
        assertFalse(afterN.legacyClaim)
        assertEquals("", afterN.stableOwner)
    }

    @Test
    fun 审查B1R9_已记录转让前旧域主提示后_更高revision的转让公告或新域主文档可更新不再锁死() {
        val newOwner = id(8)
        val seedB = SpaceDocMerge.legacySeed(member, "晚升级B", 1000)
        // 转让前先收到非域主 M 的稳定文档：owner=O、rev=3
        val preTransfer = SpaceDoc(
            name = "空间", ownerDevice = owner, epoch = 0, legacyClaim = false, revision = 3,
            devices = listOf(
                SpaceDevice(owner, "O", SyncRole.OWNER),
                SpaceDevice(admin, "M", SyncRole.MEMBER)
            ),
            publisher = admin
        )
        val afterM = SpaceDocMerge.merge(seedB, preTransfer, admin, member, "晚升级B", 2000)
        assertEquals(owner, afterM.stableOwner)
        assertEquals(3L, afterM.stableOwnerRev)
        // 路径 A：没收到 O 的旧/转让文档，直接收到新域主 N 本人的 rev=4 文档（比已记录提示更新）→ 可采纳
        val newOwnerDoc = SpaceDoc(
            name = "空间", ownerDevice = newOwner, epoch = 0, legacyClaim = false, revision = 4,
            devices = listOf(
                SpaceDevice(newOwner, "N", SyncRole.OWNER),
                SpaceDevice(member, "晚升级B", SyncRole.MEMBER, viaLegacy = true)
            ),
            publisher = newOwner
        )
        val afterN = SpaceDocMerge.merge(afterM, newOwnerDoc, newOwner, member, "晚升级B", 2500)
        assertEquals(newOwner, afterN.ownerDevice)
        assertFalse(afterN.legacyClaim)

        // 路径 B：收到已知稳定域主 O 本人发布的转让公告（publisher=O、owner=N、rev=4）→ 可采纳
        val afterM2 = SpaceDocMerge.merge(seedB, preTransfer, admin, member, "晚升级B", 2000)
        val transferDoc = newOwnerDoc.copy(publisher = owner, revision = 4)
        val afterTransfer = SpaceDocMerge.merge(afterM2, transferDoc, owner, member, "晚升级B", 2500)
        assertEquals(newOwner, afterTransfer.ownerDevice)
        assertFalse(afterTransfer.legacyClaim)
    }
}

/** 复用一个真正旧格式（v1）的空间数据，避免依赖 PairCode.newSpace 的随机输出。 */
private object SpaceDocTestSupport {
    fun legacyV1Space(): SyncSpace = PairCode.newSpace("https://ntfy.sh")
}
