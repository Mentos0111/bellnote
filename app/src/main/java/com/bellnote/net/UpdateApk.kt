package com.bellnote.net

import java.net.URI
import java.util.Locale

/**
 * 应用内更新里不依赖 Android 的规则：地址兜底、安全文件名、进度文案、签名集合比较。
 * 单独放这里，JVM 单测可以直接跑；真正联网/读包/拉起安装的代码在 ui/ApkUpdater.kt。
 */
object UpdateApk {

    /** version.json 里 downloadUrl 为空或不合法时用的固定 gitee 直链。 */
    const val FALLBACK_URL =
        "https://gitee.com/Mentos0111/bellnote/releases/download/latest/bellnote-latest.apk"

    private const val MAX_VERSION_NAME_LENGTH = 48

    /**
     * 只认 gitee.com（含子域名）的 HTTPS 地址；空值、http、别的域名一律退回固定直链。
     * downloadUrl 来自 version.json（外部输入），不能当任意 URL 直接去拉。
     */
    fun downloadUrl(raw: String?): String {
        val text = raw?.trim().orEmpty()
        return if (text.isNotEmpty() && isAllowedUrl(text)) text else FALLBACK_URL
    }

    fun isAllowedUrl(text: String): Boolean {
        val uri = runCatching { URI(text) }.getOrNull() ?: return false
        if (!"https".equals(uri.scheme, ignoreCase = true)) return false
        val host = uri.host?.lowercase(Locale.ROOT) ?: return false
        return host == "gitee.com" || host.endsWith(".gitee.com")
    }

    /**
     * versionName 会拼进文件名：只留英文字母、数字和 . _ -，其他字符换成下划线；
     * 去掉开头的点、限制长度，空的全兜底成 unknown。这样不会出现 ../ 或子目录。
     */
    fun safeVersionName(versionName: String): String {
        val cleaned = versionName.trim()
            .map { ch ->
                if (ch in 'a'..'z' || ch in 'A'..'Z' || ch in '0'..'9' ||
                    ch == '.' || ch == '-' || ch == '_'
                ) ch else '_'
            }
            .joinToString("")
            .trimStart('.')
            .take(MAX_VERSION_NAME_LENGTH)
        return cleaned.ifBlank { "unknown" }
    }

    fun apkFileName(versionName: String): String = "bellnote-${safeVersionName(versionName)}.apk"

    /** 0..100；总量未知（<=0）时返回 0，进度条用不确定态。 */
    fun progressPercent(downloaded: Long, total: Long): Int {
        if (total <= 0L) return 0
        val done = downloaded.coerceIn(0L, total)
        return ((done.toDouble() / total.toDouble()) * 100.0).toInt().coerceIn(0, 100)
    }

    /** 「已下载 1.2 MB / 12.3 MB（10%）」；总量未知时只报已经下了多少。 */
    fun progressText(downloaded: Long, total: Long): String {
        val done = downloaded.coerceAtLeast(0L)
        if (total <= 0L) return "已下载 ${megabytes(done)}"
        return "已下载 ${megabytes(done)} / ${megabytes(total)}（${progressPercent(done, total)}%）"
    }

    /** 当前 App 的签名集合和下载包的签名集合要完全一致（忽略大小写/空白），且不能为空。 */
    fun signaturesMatch(current: Set<String>, downloaded: Set<String>): Boolean {
        fun normal(values: Set<String>): Set<String> =
            values.map { it.trim().lowercase(Locale.ROOT) }.filter { it.isNotEmpty() }.toSet()
        val a = normal(current)
        return a.isNotEmpty() && a == normal(downloaded)
    }

    enum class VerifyFailure { PACKAGE, VERSION, SIGNATURE }

    /**
     * 安装前必过的三项检查：包名、versionCode、签名集合。
     * 返回 null 表示都通过；否则是没通过的那一项。纯逻辑，方便单测钉住顺序。
     */
    fun verify(
        expectedPackage: String,
        expectedVersionCode: Int,
        actualPackage: String?,
        actualVersionCode: Int,
        currentSignatures: Set<String>,
        downloadedSignatures: Set<String>,
    ): VerifyFailure? = when {
        actualPackage != expectedPackage -> VerifyFailure.PACKAGE
        actualVersionCode != expectedVersionCode -> VerifyFailure.VERSION
        !signaturesMatch(currentSignatures, downloadedSignatures) -> VerifyFailure.SIGNATURE
        else -> null
    }

    private fun megabytes(bytes: Long): String =
        String.format(Locale.US, "%.1f MB", bytes / (1024.0 * 1024.0))
}
