package com.bellnote.ui

import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 回归：点桌面图标要回到首页，不能把上次停着的编辑页原样恢复到眼前。
 * MainActivity 用 singleTask，系统会把盖在首页上面的旧编辑页清掉再进首页。
 */
class ManifestLaunchModeTest {

    @Test
    fun `MainActivity 用 singleTask 保证点桌面图标回首页`() {
        val manifest = listOf(
            File("src/main/AndroidManifest.xml"),
            File("app/src/main/AndroidManifest.xml")
        ).firstOrNull { it.isFile }
        assertNotNull("找不到 AndroidManifest.xml", manifest)
        val text = manifest!!.readText()
        val main = Regex(
            "<activity\\s+[^>]*android:name=\"\\.ui\\.MainActivity\"[^>]*>",
            RegexOption.DOT_MATCHES_ALL
        ).find(text)?.value
        assertNotNull("AndroidManifest 里没有 MainActivity", main)
        assertTrue(
            "MainActivity 的 launchMode 应为 singleTask，实际：$main",
            main!!.contains("android:launchMode=\"singleTask\"")
        )
    }
}
