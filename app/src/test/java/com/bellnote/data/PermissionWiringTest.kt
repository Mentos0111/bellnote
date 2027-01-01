package com.bellnote.data

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 权限分级/文案的静态接线断言（JVM 单测，不替代真机界面验证）。
 * 只读本卡涉及的源码/布局/文案，盯住四处口径与侧边栏一键截屏链路。
 */
class PermissionWiringTest {

    private fun projectFile(relative: String): File {
        val file = listOf(File(relative), File("app/$relative")).firstOrNull { it.isFile }
        return file ?: error("找不到文件：$relative")
    }

    private fun text(relative: String) = projectFile(relative).readText()

    @Test
    fun `引导权限顺序为日历 通知 相册 无障碍且标签分三档`() {
        val xml = text("src/main/res/layout/activity_onboarding.xml")
        val ids = listOf(
            "permCalendar", "permNotify", "permMedia", "permA11y"
        )
        ids.forEach { assertTrue("引导缺少权限行：$it", xml.contains("@+id/$it")) }
        val positions = ids.map { xml.indexOf("@+id/$it") }
        assertEqualsOrdered("引导权限顺序应为 日历→通知→相册→无障碍", positions)

        listOf(
            "日历读写（必需）",
            "通知（建议）",
            "读取相册（可选）",
            "截屏服务（无障碍，可选）"
        ).forEach { assertTrue("引导缺少标签：$it", xml.contains(it)) }
        assertTrue("引导说明应写明必需/建议/按需可选", xml.contains("日历读写是必需项"))
        assertTrue("引导说明应写明相册和截屏可按需开启", xml.contains("读取相册和截屏服务按需开启"))
    }

    @Test
    fun `引导状态文案走三档规则且无障碍用可靠判定`() {
        val kt = text("src/main/java/com/bellnote/ui/OnboardingActivity.kt")
        assertTrue("引导应使用 PermissionTiers.stateLabel", kt.contains("PermissionTiers.stateLabel"))
        assertTrue("引导应使用 warningsWhenOff 控制红色", kt.contains("PermissionTiers.warnsWhenOff"))
        assertTrue("引导无障碍应使用 ScreenCaptureService.isEnabledInSettings", kt.contains("ScreenCaptureService.isEnabledInSettings(this)"))
        assertFalse("引导不应再用 contains(packageName) 过宽判断", kt.contains("contains(packageName)"))
        assertFalse("引导不应直接读 ENABLED_ACCESSIBILITY_SERVICES", kt.contains("ENABLED_ACCESSIBILITY_SERVICES"))
        assertTrue("下一步门禁仍只看日历", kt.contains("private fun hasBasicPermissions(): Boolean = Permissions.hasCalendar(this)"))
    }

    @Test
    fun `设置页系统权限分级与标签`() {
        val layout = text("src/main/res/layout/activity_settings.xml")
        val strings = text("src/main/res/values/strings.xml")
        assertTrue("系统权限区应有分级说明", layout.contains("@string/perm_tier_note"))
        assertTrue("分级说明应写明日历必需", strings.contains("日历读写是必需项"))

        listOf("btnNotifPerm", "btnBatteryPerm", "btnAutostartPerm", "btnOpenA11y").forEach {
            assertTrue("设置页缺少按钮：$it", layout.contains("@+id/$it"))
        }
        val positions = listOf("btnNotifPerm", "btnBatteryPerm", "btnAutostartPerm", "btnOpenA11y")
            .map { layout.indexOf("@+id/$it") }
        assertEqualsOrdered("截屏服务应放到通知/电池/自启动之后的可选组", positions)

        assertTrue("通知按钮应标建议", strings.contains("建议：允许通知"))
        assertTrue("无障碍按钮应改为可选：系统侧边栏一键截屏", strings.contains("可选：系统侧边栏一键截屏"))
        assertTrue("读取相册按钮应标可选", strings.contains("允许读取相册（可选）"))
        assertTrue("相册提醒开关应说明只影响自动发现截图", strings.contains("不影响手动截图识别"))
        assertTrue("电池白名单应标可选仅后台推送", layout.contains("可选（仅后台推送）：电池白名单"))
        assertTrue("自启动应标可选仅后台推送", layout.contains("可选（仅后台推送）：自启动"))
    }

    @Test
    fun `帮助与隐私文案统一为可选口径且不承诺必须开启`() {
        val settings = text("src/main/java/com/bellnote/ui/SettingsActivity.kt")
        val main = text("src/main/java/com/bellnote/ui/MainActivity.kt")
        val privacy = text("src/main/java/com/bellnote/util/PrivacyText.kt")
        val strings = text("src/main/res/values/strings.xml")

        assertTrue("设置帮助应说明无障碍只影响侧边栏一键自动截屏", settings.contains("只影响从系统侧边栏点一下自动截屏"))
        assertTrue("设置帮助应说明不读输入内容", settings.contains("不读输入内容"))
        assertTrue("设置帮助应说明不开也能手动截图", settings.contains("不开也能手动截图识别或分享记待办"))
        assertTrue("侧边栏说明应把无障碍写成可选并给出手动替代", main.contains("手动截图识别或分享记待办"))
        assertTrue("侧边栏说明不应再写无障碍是自动截屏的前提", !main.contains("前提是开过「截屏服务」（无障碍）"))
        assertTrue("隐私文案应说明不读输入内容", privacy.contains("不读输入内容"))
        assertTrue("隐私文案应说明不开也能手动截图", privacy.contains("不开也能手动截图识别/分享"))
        assertTrue("无障碍帮助文案应标可选", strings.contains("不开也能手动截图识别或分享"))
    }

    @Test
    fun `体检无障碍未开改为 OK 可选提示且通知仍按原警告规则`() {
        val inspector = text("src/main/java/com/bellnote/service/HealthInspector.kt")
        val a11yBlock = inspector.substringAfter("// 4) 无障碍截屏").substringBefore("// 5)")
        assertTrue(
            "体检 a11y 应使用 PermissionTiers 的可选状态",
            a11yBlock.contains("PermissionTiers.healthStatus(PermissionTiers.Tier.OPTIONAL, a11y)")
        )
        assertFalse("体检 a11y 区块不应再出现 WARN", a11yBlock.contains("HealthCheck.Status.WARN"))
        assertTrue("体检 a11y 标签应为截屏服务（可选）", a11yBlock.contains("截屏服务（可选）"))
        assertTrue("体检应给出未开启可选提示", a11yBlock.contains("未开启（可选）：想从系统侧边栏一键截屏时再开"))
        assertTrue("体检已开应提示侧边栏一键截屏可用", a11yBlock.contains("已开启：侧边栏一键截屏可用"))
        assertTrue(
            "通知仍按建议档（未开 WARN）",
            inspector.contains("PermissionTiers.healthStatus(PermissionTiers.Tier.RECOMMENDED, notifyOn)")
        )
    }

    private fun assertEqualsOrdered(message: String, positions: List<Int>) {
        assertTrue("$message，实际位置：$positions", positions.all { it >= 0 })
        assertTrue("$message，实际位置：$positions", positions == positions.sorted())
    }
}
