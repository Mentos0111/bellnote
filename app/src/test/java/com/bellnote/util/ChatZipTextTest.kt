package com.bellnote.util

import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.nio.charset.Charset
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/**
 * 微信 / QQ 聊天记录包的读法（纯逻辑，不碰 Android）。
 *
 * 真实包长这样：一个 zip，里面只有一个「聊天记录.txt」，正文一行字。
 * 名字是 GBK 编码、正文是 UTF-8 —— 这两条都按真机导出的包测过。
 */
class ChatZipTextTest {

    private val gbk: Charset = Charset.forName("GBK")

    @Test
    fun `微信那种包能读出正文`() {
        val body = "·通知：大家今天下午14：05到风雨馆集合，测试俯卧撑仰卧起坐"
        val zip = zipOf("聊天记录.txt" to body.toByteArray(Charsets.UTF_8))
        assertEquals(body, ChatZipText.read(ByteArrayInputStream(zip)))
    }

    @Test
    fun `文件名是 GBK 编码时也能读出正文`() {
        val body = "周五下午三点交实验报告"
        val zip = zipOf("聊天记录.txt" to body.toByteArray(Charsets.UTF_8), charset = gbk)
        assertEquals(body, ChatZipText.read(ByteArrayInputStream(zip)))
    }

    @Test
    fun `正文是 GBK 编码时也能读出来`() {
        val body = "明晚十点前交作业"
        val zip = zipOf("聊天记录.txt" to body.toByteArray(gbk), charset = gbk)
        assertEquals(body, ChatZipText.read(ByteArrayInputStream(zip)))
    }

    @Test
    fun `包里只有图片和语音时返回空串`() {
        val zip = zipOf(
            "voice.amr" to byteArrayOf(0x00, 0x01, 0x02, 0x00),
            "cover.png" to byteArrayOf(0x00, 0x11, 0x00, 0x22)
        )
        assertEquals("", ChatZipText.read(ByteArrayInputStream(zip)))
    }

    @Test
    fun `多个文字文件按顺序拼起来`() {
        val zip = zipOf(
            "a.txt" to "第一条".toByteArray(Charsets.UTF_8),
            "b.txt" to "第二条".toByteArray(Charsets.UTF_8)
        )
        assertEquals("第一条\n第二条", ChatZipText.read(ByteArrayInputStream(zip)))
    }

    @Test
    fun `不是 zip 时返回空串、不崩`() {
        val junk = "这只是一个普通文本".toByteArray(Charsets.UTF_8)
        assertEquals("", ChatZipText.read(ByteArrayInputStream(junk)))
    }

    private fun zipOf(
        vararg entries: Pair<String, ByteArray>,
        charset: Charset = Charsets.UTF_8
    ): ByteArray {
        val out = ByteArrayOutputStream()
        ZipOutputStream(out, charset).use { zip ->
            for ((name, bytes) in entries) {
                zip.putNextEntry(ZipEntry(name))
                zip.write(bytes)
                zip.closeEntry()
            }
        }
        return out.toByteArray()
    }
}
