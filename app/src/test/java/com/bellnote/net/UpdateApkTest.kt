package com.bellnote.net

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 应用内更新的纯逻辑：地址兜底、安全文件名、进度文案、签名比较、三项校验。 */
class UpdateApkTest {

    @Test
    fun `空地址退回固定的 gitee 直链`() {
        assertEquals(UpdateApk.FALLBACK_URL, UpdateApk.downloadUrl(null))
        assertEquals(UpdateApk.FALLBACK_URL, UpdateApk.downloadUrl(""))
        assertEquals(UpdateApk.FALLBACK_URL, UpdateApk.downloadUrl("   "))
    }

    @Test
    fun `非 https 的地址不采用`() {
        assertEquals(UpdateApk.FALLBACK_URL, UpdateApk.downloadUrl("http://gitee.com/a.apk"))
        assertEquals(UpdateApk.FALLBACK_URL, UpdateApk.downloadUrl("ftp://gitee.com/a.apk"))
        assertEquals(UpdateApk.FALLBACK_URL, UpdateApk.downloadUrl("file:///sdcard/a.apk"))
        assertEquals(UpdateApk.FALLBACK_URL, UpdateApk.downloadUrl("javascript:alert(1)"))
        assertEquals(UpdateApk.FALLBACK_URL, UpdateApk.downloadUrl("不是地址"))
    }

    @Test
    fun `不是 gitee 的地址退回固定直链`() {
        assertEquals(UpdateApk.FALLBACK_URL, UpdateApk.downloadUrl("https://evil.example.com/a.apk"))
        assertEquals(UpdateApk.FALLBACK_URL, UpdateApk.downloadUrl("https://gitee.com.evil.example/a.apk"))
        assertEquals(UpdateApk.FALLBACK_URL, UpdateApk.downloadUrl("https://notgitee.com/a.apk"))
    }

    @Test
    fun `gitee 的 https 地址原样采用`() {
        val url = "https://gitee.com/Mentos0111/bellnote/releases/download/latest/bellnote-latest.apk"
        assertEquals(url, UpdateApk.downloadUrl(url))
        assertEquals(url, UpdateApk.downloadUrl("  $url  "))
        assertTrue(UpdateApk.downloadUrl("https://raw.gitee.com/a.apk").startsWith("https://raw.gitee.com/"))
    }

    @Test
    fun `版本名里只留安全字符`() {
        assertEquals("3.22.2-rc.5", UpdateApk.safeVersionName("3.22.2-rc.5"))
        assertEquals("3.22.2_rc.5", UpdateApk.safeVersionName("3.22.2 rc.5"))
        assertEquals("3.22_2", UpdateApk.safeVersionName(" 3.22/2 "))
        assertEquals("bellnote-3.22.2-rc.5.apk", UpdateApk.apkFileName("3.22.2-rc.5"))
    }

    @Test
    fun `路径穿越写不进别的目录`() {
        val safe = UpdateApk.safeVersionName("../../etc/passwd")
        assertFalse(safe.contains('/'))
        assertFalse(safe.contains('\\'))
        assertFalse(safe.startsWith("."))
        assertTrue(safe.startsWith("_"))
        val file = UpdateApk.apkFileName("../../etc/passwd")
        assertTrue(file.startsWith("bellnote-"))
        assertTrue(file.endsWith(".apk"))
        assertFalse(file.contains('/'))
        assertFalse(file.contains('\\'))
        assertFalse(file.startsWith("."))
        assertEquals("bellnote-unknown.apk", UpdateApk.apkFileName("..."))
    }

    @Test
    fun `空版本名给个兜底文件名`() {
        assertEquals("unknown", UpdateApk.safeVersionName(""))
        assertEquals("unknown", UpdateApk.safeVersionName("   "))
        assertEquals("unknown", UpdateApk.safeVersionName(".."))
        assertEquals("bellnote-unknown.apk", UpdateApk.apkFileName(""))
    }

    @Test
    fun `超长版本名会截断`() {
        val safe = UpdateApk.safeVersionName("a".repeat(80))
        assertEquals(48, safe.length)
        assertEquals("a".repeat(48), safe)
    }

    @Test
    fun `进度百分比夹在 0 到 100`() {
        assertEquals(0, UpdateApk.progressPercent(0, 100))
        assertEquals(50, UpdateApk.progressPercent(50, 100))
        assertEquals(100, UpdateApk.progressPercent(100, 100))
        assertEquals(100, UpdateApk.progressPercent(150, 100))
        assertEquals(0, UpdateApk.progressPercent(-5, 100))
        assertEquals(0, UpdateApk.progressPercent(50, 0))
        assertEquals(0, UpdateApk.progressPercent(50, -1))
    }

    @Test
    fun `进度文案带上已下和总量`() {
        val mb = 1024L * 1024L
        assertEquals("已下载 1.0 MB / 10.0 MB（10%）", UpdateApk.progressText(mb, 10 * mb))
        assertEquals("已下载 0.0 MB / 0.0 MB（0%）", UpdateApk.progressText(0, 100))
        assertEquals("已下载 10.0 MB / 10.0 MB（100%）", UpdateApk.progressText(10 * mb, 10 * mb))
    }

    @Test
    fun `总量未知时只报已下载`() {
        assertEquals("已下载 0.0 MB", UpdateApk.progressText(0, -1))
        assertEquals("已下载 1.5 MB", UpdateApk.progressText(1572864, 0))
    }

    @Test
    fun `签名集合要完全一致才算通过`() {
        assertTrue(UpdateApk.signaturesMatch(setOf("aa", "bb"), setOf("aa", "bb")))
        assertFalse(UpdateApk.signaturesMatch(setOf("aa", "bb"), setOf("aa")))
        assertFalse(UpdateApk.signaturesMatch(setOf("aa"), setOf("aa", "bb")))
        assertFalse(UpdateApk.signaturesMatch(setOf("aa"), setOf("cc")))
        assertFalse(UpdateApk.signaturesMatch(emptySet(), emptySet()))
        assertFalse(UpdateApk.signaturesMatch(setOf(""), setOf("")))
    }

    @Test
    fun `签名比较忽略大小写和空白`() {
        assertTrue(UpdateApk.signaturesMatch(setOf(" AA ", "bb"), setOf("aa", " BB ")))
    }

    @Test
    fun `校验三项全过才返回空`() {
        assertNull(
            UpdateApk.verify(
                expectedPackage = "com.bellnote",
                expectedVersionCode = 32202,
                actualPackage = "com.bellnote",
                actualVersionCode = 32202,
                currentSignatures = setOf("aa"),
                downloadedSignatures = setOf("aa"),
            )
        )
    }

    @Test
    fun `包名或版本或签名不过都会指出原因`() {
        assertEquals(
            UpdateApk.VerifyFailure.PACKAGE,
            UpdateApk.verify(
                expectedPackage = "com.bellnote",
                expectedVersionCode = 32202,
                actualPackage = "com.other",
                actualVersionCode = 32202,
                currentSignatures = setOf("aa"),
                downloadedSignatures = setOf("aa"),
            )
        )
        assertEquals(
            UpdateApk.VerifyFailure.VERSION,
            UpdateApk.verify(
                expectedPackage = "com.bellnote",
                expectedVersionCode = 32202,
                actualPackage = "com.bellnote",
                actualVersionCode = 32201,
                currentSignatures = setOf("aa"),
                downloadedSignatures = setOf("aa"),
            )
        )
        assertEquals(
            UpdateApk.VerifyFailure.SIGNATURE,
            UpdateApk.verify(
                expectedPackage = "com.bellnote",
                expectedVersionCode = 32202,
                actualPackage = "com.bellnote",
                actualVersionCode = 32202,
                currentSignatures = setOf("aa"),
                downloadedSignatures = setOf("bb"),
            )
        )
    }
}
