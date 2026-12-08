package com.bellnote.util

import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.nio.charset.Charset
import java.util.zip.ZipInputStream

/**
 * 微信 / QQ 里「转发 → 选择手机中的应用」递过来的不是一段文字，而是一个 .zip
 * （里面通常只有一个「聊天记录.txt」，正文就在里面）。这里把包里的文字抠出来，
 * 交给 [com.bellnote.parser.QuickParse] 去认时间。
 *
 * 几条边界，都是踩过的：
 * - 只读文字类文件（txt / html / md / json / csv），图片、语音、视频一律跳过；
 * - 单文件最多读 256 KB、最多看 200 个条目，防「压缩炸弹」把内存吃光；
 * - 文件名是 GBK 编码的（微信就用 GBK 存名字），正文多半是 UTF-8 —— 两种都试。
 */
object ChatZipText {

    private const val MAX_ENTRY_BYTES = 256 * 1024
    private const val MAX_ENTRIES = 200
    private val TEXT_SUFFIXES = listOf(".txt", ".html", ".htm", ".md", ".json", ".csv")
    private val GBK: Charset = Charset.forName("GBK")

    /**
     * 把包里的文字全读出来，多个文件按顺序用换行拼起来；一个字的没找到返回空串。
     * 不是 zip 时抛 [java.util.zip.ZipException]，由调用方决定怎么提示。
     */
    fun read(input: InputStream): String {
        val texts = ArrayList<String>()
        var firstOtherEntry: ByteArray? = null
        var seen = 0

        ZipInputStream(BufferedInputStream(input), GBK).use { zip ->
            var entry = zip.nextEntry
            while (entry != null && seen < MAX_ENTRIES) {
                seen++
                if (!entry.isDirectory) {
                    val bytes = readLimited(zip, MAX_ENTRY_BYTES)
                    if (isTextName(entry.name)) {
                        decode(bytes)?.let(texts::add)
                    } else if (firstOtherEntry == null) {
                        firstOtherEntry = bytes
                    }
                }
                zip.closeEntry()
                entry = zip.nextEntry
            }
        }

        // 有的包把正文存成一个没后缀的文件：一个文字文件都没认出来时，试第一个条目。
        if (texts.isEmpty()) {
            firstOtherEntry?.let { decode(it)?.let(texts::add) }
        }
        return texts.joinToString("\n") { it.trim() }.trim()
    }

    private fun isTextName(name: String): Boolean {
        val lower = name.lowercase()
        return TEXT_SUFFIXES.any { lower.endsWith(it) }
    }

    /** 先按 UTF-8 解，解出乱码再按 GBK 解；两种都解不好就当它不是文字。 */
    private fun decode(bytes: ByteArray): String? {
        if (bytes.isEmpty()) return null
        if (bytes.any { it == 0.toByte() }) return null
        for (charset in listOf(Charsets.UTF_8, GBK)) {
            val text = String(bytes, charset).trim()
            if (text.isNotEmpty() && !text.contains('\uFFFD')) return text
        }
        return null
    }

    private fun readLimited(input: InputStream, limit: Int): ByteArray {
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(8 * 1024)
        var total = 0
        while (total < limit) {
            val read = input.read(buffer, 0, minOf(buffer.size, limit - total))
            if (read <= 0) break
            out.write(buffer, 0, read)
            total += read
        }
        return out.toByteArray()
    }
}
