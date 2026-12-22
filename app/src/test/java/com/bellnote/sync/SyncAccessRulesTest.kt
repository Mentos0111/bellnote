package com.bellnote.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 2026-12-22 确认的同步角色/名单/空间名规则（纯 JVM）。 */
class SyncAccessRulesTest {

    private val owner = "owner-device"
    private val admin = "admin-device"
    private val member = "member-device"
    private val other = "other-device"
    private val pending = "pending-device"
    private val assigned = setOf(owner, admin, member, other)

    // ---------- 勾选与名单 ----------

    @Test
    fun `新事项默认不勾 不发给任何设备`() {
        val p = EventSyncPolicy()
        assertFalse(p.enabled)
        assertTrue(SyncAccessRules.recipients(p, assigned, member).isEmpty())
    }

    @Test
    fun `勾上默认全部设备 且创建者永远在名单里`() {
        assertEquals(assigned, SyncAccessRules.recipients(EventSyncPolicy.ALL_DEVICES, assigned, member))
        assertEquals(setOf(member), SyncAccessRules.recipients(EventSyncPolicy.ALL_DEVICES, emptySet(), member))
    }

    @Test
    fun `指定设备只在名单里发 创建者补回`() {
        val p = EventSyncPolicy(enabled = true, targets = setOf(admin))
        assertEquals(setOf(admin, member), SyncAccessRules.recipients(p, assigned, member))
        // 别人想把创建者踢出名单 → 创建者仍被补回
        val sneak = EventSyncPolicy(enabled = true, targets = setOf(owner))
        assertTrue(SyncAccessRules.recipients(sneak, assigned, member).contains(member))
    }

    @Test
    fun `改名单时返回被移出的设备 创建者不会被移出`() {
        val before = EventSyncPolicy(enabled = true, targets = setOf(owner, admin, member))
        val after = EventSyncPolicy(enabled = true, targets = setOf(owner))
        assertEquals(setOf(admin), SyncAccessRules.removedRecipients(before, after, assigned, member))
        // 取消勾选 → 除创建者外全部删副本
        val off = EventSyncPolicy(enabled = false)
        assertEquals(setOf(owner, admin), SyncAccessRules.removedRecipients(before, off, assigned, member))
    }

    // ---------- 角色权限矩阵 ----------

    @Test
    fun `待分配什么都看不到也不能操作或邀请`() {
        assertFalse(SyncAccessRules.canViewSpaceContent(SyncRole.PENDING))
        assertFalse(SyncAccessRules.canCreateEvent(SyncRole.PENDING))
        assertFalse(SyncAccessRules.canEditEvent(SyncRole.PENDING, pending, pending))
        assertFalse(SyncAccessRules.canDeleteEventEverywhere(SyncRole.PENDING, pending, pending))
        assertFalse(SyncAccessRules.canInvite(SyncRole.PENDING))
        assertFalse(SyncAccessRules.canResolveConflict(SyncRole.PENDING))
        assertFalse(SyncAccessRules.canManageDevices(SyncRole.PENDING))
        assertTrue(SyncAccessRules.canViewSpaceContent(SyncRole.MEMBER))
        assertTrue(SyncAccessRules.canInvite(SyncRole.MEMBER))
    }

    @Test
    fun `成员只能改删自己创建的事项 别人的只读`() {
        assertTrue(SyncAccessRules.canEditEvent(SyncRole.MEMBER, member, member))
        assertFalse(SyncAccessRules.canEditEvent(SyncRole.MEMBER, member, owner))
        assertTrue(SyncAccessRules.canDeleteEventEverywhere(SyncRole.MEMBER, member, member))
        assertFalse(SyncAccessRules.canDeleteEventEverywhere(SyncRole.MEMBER, member, owner))
    }

    @Test
    fun `域主和管理者能改任何事项内容 但删除全场只能是创建者`() {
        for (r in listOf(SyncRole.OWNER, SyncRole.ADMIN)) {
            assertTrue(SyncAccessRules.canEditEvent(r, admin, member))
            assertTrue(SyncAccessRules.canEditEvent(r, owner, owner))
            assertFalse(SyncAccessRules.canDeleteEventEverywhere(r, owner, member))
            assertFalse(SyncAccessRules.canDeleteEventEverywhere(r, admin, member))
        }
        assertTrue(SyncAccessRules.canDeleteEventEverywhere(SyncRole.MEMBER, member, member))
    }

    @Test
    fun `创建者离场后 域主和管理者可接管并从空间彻底删除`() {
        assertTrue(SyncAccessRules.canDeleteEventEverywhere(SyncRole.OWNER, owner, member, creatorLeft = true))
        assertTrue(SyncAccessRules.canDeleteEventEverywhere(SyncRole.ADMIN, admin, member, creatorLeft = true))
        assertFalse(SyncAccessRules.canDeleteEventEverywhere(SyncRole.MEMBER, other, member, creatorLeft = true))
        assertFalse(SyncAccessRules.canEditEvent(SyncRole.MEMBER, member, member, creatorLeft = true))
        // 域主/管理者依然能改内容
        assertTrue(SyncAccessRules.canEditEvent(SyncRole.ADMIN, admin, member, creatorLeft = true))
    }

    @Test
    fun `只有域主能管设备 改名和改空间`() {
        assertTrue(SyncAccessRules.canManageDevices(SyncRole.OWNER))
        assertFalse(SyncAccessRules.canManageDevices(SyncRole.ADMIN))
        assertFalse(SyncAccessRules.canManageDevices(SyncRole.MEMBER))
        assertTrue(SyncAccessRules.canRenameSpace(SyncRole.OWNER))
        assertFalse(SyncAccessRules.canRenameSpace(SyncRole.ADMIN))
        assertFalse(SyncAccessRules.canChangeSpaceSettings(SyncRole.ADMIN))
    }

    @Test
    fun `只有域主和管理者能处理冲突`() {
        assertTrue(SyncAccessRules.canResolveConflict(SyncRole.OWNER))
        assertTrue(SyncAccessRules.canResolveConflict(SyncRole.ADMIN))
        assertFalse(SyncAccessRules.canResolveConflict(SyncRole.MEMBER))
    }

    @Test
    fun `域主转让后原域主变管理者`() {
        assertEquals(SyncRole.ADMIN, SyncAccessRules.roleAfterTransfer(SyncRole.OWNER))
        assertEquals(SyncRole.MEMBER, SyncAccessRules.roleAfterTransfer(SyncRole.MEMBER))
    }

    @Test
    fun `域主必须转让才能退出 只剩域主一台不能退出 成员可退出`() {
        assertFalse(SyncAccessRules.canExit(SyncRole.OWNER, ownerIsLastDevice = true))
        assertFalse(SyncAccessRules.canExit(SyncRole.OWNER, ownerIsLastDevice = false))
        assertTrue(SyncAccessRules.canExit(SyncRole.ADMIN, ownerIsLastDevice = false))
        assertTrue(SyncAccessRules.canExit(SyncRole.MEMBER, ownerIsLastDevice = false))
    }

    // ---------- 空间名 ----------

    @Test
    fun `空间名 1 到 20 字 去首尾空白 拒绝空和超长`() {
        assertEquals("家庭", SyncSpaceName.valid("  家庭  "))
        assertEquals("一".repeat(20), SyncSpaceName.valid("一".repeat(20)))
        assertNull(SyncSpaceName.valid(""))
        assertNull(SyncSpaceName.valid("   "))
        assertNull(SyncSpaceName.valid("一".repeat(21)))
        assertNull(SyncSpaceName.valid("带\n换行"))
        assertEquals("我的空间", SyncSpaceName.DEFAULT_OLD_SPACE)
        assertEquals("未命名空间", SyncSpaceName.UNNAMED_LEGACY_JOIN)
    }

    @Test
    fun `重名列表自动加短编号 不重名不变`() {
        assertEquals(listOf("家（1）", "工作", "家（2）"), SyncSpaceName.labels(listOf("家", "工作", "家")))
        assertEquals(listOf("家", "工作"), SyncSpaceName.labels(listOf("家", "工作")))
    }
}
