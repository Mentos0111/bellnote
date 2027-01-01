package com.bellnote.ui

import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 回归：无障碍服务、系统侧边栏入口和一键截屏链路必须完整保留。
 * 只做静态接线断言，不等于真机一键截屏验证。
 */
class SidebarWiringTest {

    private fun projectFile(relative: String): File {
        val file = listOf(File(relative), File("app/$relative")).firstOrNull { it.isFile }
        return file ?: error("找不到文件：$relative")
    }

    private fun text(relative: String) = projectFile(relative).readText()

    private val manifest by lazy { text("src/main/AndroidManifest.xml") }

    @Test
    fun `无障碍截屏服务仍在清单并可被系统绑定`() {
        val service = Regex(
            "<service\\s+[^>]*android:name=\"\\.service\\.ScreenCaptureService\"[^>]*>[\\s\\S]*?</service>",
            RegexOption.DOT_MATCHES_ALL
        ).find(manifest)?.value
        assertNotNull("清单里缺少 ScreenCaptureService", service)
        assertTrue("截屏服务应声明 BIND_ACCESSIBILITY_SERVICE", service!!.contains("android.permission.BIND_ACCESSIBILITY_SERVICE"))
        assertTrue("截屏服务应保留 AccessibilityService intent-filter", service.contains("android.accessibilityservice.AccessibilityService"))
        assertTrue("截屏服务应保留 accessibilityservice 配置", service.contains("android.accessibilityservice"))
        val source = text("src/main/java/com/bellnote/service/ScreenCaptureService.kt")
        assertTrue("截屏服务类应仍在", source.contains("class ScreenCaptureService : AccessibilityService()"))
        assertTrue("应保留可靠的开关判定", source.contains("fun isEnabledInSettings"))
    }

    @Test
    fun `系统侧边栏入口仍指向一键截屏页面`() {
        val alias = Regex(
            "<activity-alias\\s+[^>]*android:name=\"\\.ui\\.SidebarEntry\"[^>]*>[\\s\\S]*?</activity-alias>",
            RegexOption.DOT_MATCHES_ALL
        ).find(manifest)?.value
        assertNotNull("清单里缺少 SidebarEntry alias", alias)
        assertTrue("入口应仍指向 SidebarCaptureActivity", alias!!.contains("android:targetActivity=\".ui.SidebarCaptureActivity\""))
        assertTrue("入口应保持 exported", alias.contains("android:exported=\"true\""))
        assertTrue("入口应保留 MAIN", alias.contains("android.intent.action.MAIN"))
        assertTrue("入口应保留 LAUNCHER", alias.contains("android.intent.category.LAUNCHER"))

        val capture = Regex(
            "<activity\\s+[^>]*android:name=\"\\.ui\\.SidebarCaptureActivity\"[^>]*/>",
            RegexOption.DOT_MATCHES_ALL
        ).find(manifest)?.value
        assertNotNull("清单里缺少 SidebarCaptureActivity", capture)
        assertTrue("一键截屏页面应保持 exported", capture!!.contains("android:exported=\"true\""))
        val entrySource = text("src/main/java/com/bellnote/util/SidebarEntry.kt")
        assertTrue("入口 alias 常量应仍在", entrySource.contains("com.bellnote.ui.SidebarEntry"))
    }

    @Test
    fun `一键截屏流程源码仍在且未加新门禁`() {
        val capture = text("src/main/java/com/bellnote/ui/SidebarCaptureActivity.kt")
        assertTrue("SidebarCaptureActivity 应仍在", capture.contains("class SidebarCaptureActivity"))
        assertTrue("应仍等待无障碍服务连接", capture.contains("ScreenCaptureService.awaitConnection"))
        assertTrue("应仍触发截屏", capture.contains("ScreenCaptureService.capture"))
        assertTrue("应仍使用可靠开关判定", capture.contains("ScreenCaptureService.isEnabledInSettings"))
        assertTrue("服务应仍可判断已连接", text("src/main/java/com/bellnote/service/ScreenCaptureService.kt").contains("fun isConnected()"))
    }
}
