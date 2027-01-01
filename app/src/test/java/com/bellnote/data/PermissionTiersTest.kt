package com.bellnote.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 权限三档分级：状态文案、颜色警告、体检 pending、引导门禁（纯逻辑，不碰 Android）。 */
class PermissionTiersTest {

    @Test
    fun `必需未开显示未开启并计入待优化`() {
        assertEquals("未开启", PermissionTiers.stateLabel(PermissionTiers.Tier.REQUIRED, enabled = false))
        assertTrue(PermissionTiers.warnsWhenOff(PermissionTiers.Tier.REQUIRED))
        assertEquals(
            HealthCheck.Status.BAD,
            PermissionTiers.healthStatus(PermissionTiers.Tier.REQUIRED, enabled = false)
        )
        assertTrue(PermissionTiers.countsAsPending(PermissionTiers.Tier.REQUIRED, enabled = false))
        assertTrue(PermissionTiers.blocksNext(PermissionTiers.Tier.REQUIRED))
    }

    @Test
    fun `建议未开仍显示建议开启并按原逻辑计入待优化`() {
        assertEquals("建议开启", PermissionTiers.stateLabel(PermissionTiers.Tier.RECOMMENDED, enabled = false))
        assertFalse(PermissionTiers.warnsWhenOff(PermissionTiers.Tier.RECOMMENDED))
        assertEquals(
            HealthCheck.Status.WARN,
            PermissionTiers.healthStatus(PermissionTiers.Tier.RECOMMENDED, enabled = false)
        )
        assertTrue(PermissionTiers.countsAsPending(PermissionTiers.Tier.RECOMMENDED, enabled = false))
        assertFalse(PermissionTiers.blocksNext(PermissionTiers.Tier.RECOMMENDED))
    }

    @Test
    fun `可选未开显示未开启可选且不拉高首页灯`() {
        assertEquals("未开启（可选）", PermissionTiers.stateLabel(PermissionTiers.Tier.OPTIONAL, enabled = false))
        assertFalse(PermissionTiers.warnsWhenOff(PermissionTiers.Tier.OPTIONAL))
        assertEquals(
            HealthCheck.Status.OK,
            PermissionTiers.healthStatus(PermissionTiers.Tier.OPTIONAL, enabled = false)
        )
        assertFalse(PermissionTiers.countsAsPending(PermissionTiers.Tier.OPTIONAL, enabled = false))
        assertFalse(PermissionTiers.blocksNext(PermissionTiers.Tier.OPTIONAL))
    }

    @Test
    fun `可选未开的体检项不进入 pending 也不改变首页灯`() {
        val a11y = HealthCheck.Item(
            "a11y",
            "截屏服务（可选）",
            PermissionTiers.healthStatus(PermissionTiers.Tier.OPTIONAL, enabled = false),
            "未开启（可选）：想从系统侧边栏一键截屏时再开",
            HealthCheck.Action.ACCESSIBILITY
        )
        val items = listOf(
            HealthCheck.Item("calendar_permission", "日历权限", HealthCheck.Status.OK, "已授权读写日历"),
            a11y
        )
        assertTrue(HealthCheck.pending(items).isEmpty())
        assertEquals("一切正常", HealthCheck.summary(items))
        assertEquals(HealthCheck.Status.OK, HealthCheck.indicator(items)?.status)
    }

    @Test
    fun `已开启统一显示已开启且不再算待优化`() {
        PermissionTiers.Tier.values().forEach { tier ->
            assertEquals("已开启", PermissionTiers.stateLabel(tier, enabled = true))
            assertEquals(HealthCheck.Status.OK, PermissionTiers.healthStatus(tier, enabled = true))
            assertFalse(PermissionTiers.countsAsPending(tier, enabled = true))
        }
    }
}
