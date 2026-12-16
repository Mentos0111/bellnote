package com.bellnote.sync

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction

/**
 * 同步快照的规范二进制格式（加密前的明文）。
 *
 * 头部：魔数 "BNSNAP01"（8 字节）+ 格式版本（1 字节）+ 版本数量（4 字节，大端）。
 * 之后按 (todoId, deviceId, seq) 严格升序排列的版本记录。
 * 乱序、重复、尾部多余字节、未知版本、缺字符串、超限 —— 一律 SyncFormatException。
 */
object SyncSnapshot {

    private val MAGIC = "BNSNAP01".toByteArray(Charsets.US_ASCII)
    const val FORMAT_VERSION = 1

    fun encode(versions: List<SyncVersion>): ByteArray {
        val sorted = versions.sortedWith(compareBy({ it.todoId }, { it.deviceId }, { it.seq }))
        SyncValidate.versions(sorted)?.let { throw SyncFormatException(it, "invalid snapshot: $it") }
        val sink = Sink()
        sink.raw(MAGIC)
        sink.u8(FORMAT_VERSION)
        sink.i32(sorted.size)
        var prev: SyncVersion? = null
        for (v in sorted) {
            val p = prev
            if (p != null && compareVersion(p, v) >= 0) {
                throw SyncFormatException("bad-order", "versions must be unique and sorted")
            }
            writeVersion(sink, v)
            prev = v
        }
        val out = sink.toByteArray()
        if (out.size > SyncLimits.MAX_SNAPSHOT_BYTES) throw SyncFormatException("too-large")
        return out
    }

    fun decode(bytes: ByteArray): List<SyncVersion> {
        if (bytes.size > SyncLimits.MAX_SNAPSHOT_BYTES) throw SyncFormatException("too-large")
        val src = Source(bytes)
        val magic = src.raw(MAGIC.size)
        if (!magic.contentEquals(MAGIC)) throw SyncFormatException("bad-magic")
        val version = src.u8()
        if (version != FORMAT_VERSION) throw SyncFormatException("bad-version")
        val count = src.i32()
        if (count < 0 || count > SyncLimits.MAX_VERSIONS) throw SyncFormatException("bad-count")
        val out = ArrayList<SyncVersion>(minOf(count, 4096))
        val keys = HashSet<String>()
        var prev: SyncVersion? = null
        for (i in 0 until count) {
            val v = readVersion(src)
            SyncValidate.version(v)?.let { throw SyncFormatException(it, "invalid version: $it") }
            val p = prev
            if (p != null && compareVersion(p, v) >= 0) throw SyncFormatException("bad-order")
            if (!keys.add(v.key)) throw SyncFormatException("duplicate-version")
            out.add(v)
            prev = v
        }
        if (src.remaining() != 0) throw SyncFormatException("trailing-bytes")
        return out
    }

    private fun compareVersion(a: SyncVersion, b: SyncVersion): Int {
        val c1 = a.todoId.compareTo(b.todoId)
        if (c1 != 0) return c1
        val c2 = a.deviceId.compareTo(b.deviceId)
        if (c2 != 0) return c2
        return a.seq.compareTo(b.seq)
    }

    private fun writeVersion(sink: Sink, v: SyncVersion) {
        sink.str(v.todoId)
        sink.str(v.deviceId)
        sink.i64(v.seq)
        sink.u16(v.vector.size)
        for ((device, seq) in v.vector.entries.sortedBy { it.key }) {
            sink.str(device)
            sink.i64(seq)
        }
        sink.bool(v.content.present)
        sink.str(v.content.title)
        sink.i64(v.content.startMillis)
        sink.i32(v.content.durationMinutes)
        val note = v.content.note
        sink.bool(note != null)
        if (note != null) sink.str(note)
        sink.str(v.content.repeat)
    }

    private fun readVersion(src: Source): SyncVersion {
        val todoId = src.str()
        val deviceId = src.str()
        val seq = src.i64()
        val vectorSize = src.u16()
        if (vectorSize <= 0 || vectorSize > SyncLimits.MAX_VECTOR_CLOCKS) throw SyncFormatException("bad-vector")
        val vector = LinkedHashMap<String, Long>()
        for (i in 0 until vectorSize) {
            val device = src.str()
            val value = src.i64()
            if (vector.containsKey(device)) throw SyncFormatException("bad-vector")
            vector[device] = value
        }
        val present = src.bool()
        val title = src.str()
        val start = src.i64()
        val duration = src.i32()
        val hasNote = src.bool()
        val note = if (hasNote) src.str() else null
        val repeat = src.str()
        return SyncVersion(todoId, deviceId, seq, vector, TodoContent(title, start, duration, note, repeat, present))
    }

    private class Sink {
        private val out = ByteArrayOutputStream()

        fun raw(bytes: ByteArray) = out.write(bytes)
        fun u8(v: Int) = out.write(v and 0xFF)
        fun u16(v: Int) {
            out.write((v ushr 8) and 0xFF)
            out.write(v and 0xFF)
        }
        fun i32(v: Int) {
            out.write((v ushr 24) and 0xFF)
            out.write((v ushr 16) and 0xFF)
            out.write((v ushr 8) and 0xFF)
            out.write(v and 0xFF)
        }
        fun i64(v: Long) {
            for (shift in intArrayOf(56, 48, 40, 32, 24, 16, 8, 0)) out.write(((v ushr shift) and 0xFF).toInt())
        }
        fun bool(v: Boolean) = out.write(if (v) 1 else 0)
        fun str(v: String) {
            val bytes = utf8(v)
            if (bytes.size > SyncLimits.MAX_STRING_BYTES) throw SyncFormatException("bad-string")
            u16(bytes.size)
            raw(bytes)
        }
        fun toByteArray(): ByteArray = out.toByteArray()
    }

    private class Source(private val bytes: ByteArray) {
        private var pos = 0

        fun remaining(): Int = bytes.size - pos

        private fun need(n: Int) {
            if (n < 0 || remaining() < n) throw SyncFormatException("truncated")
        }
        fun u8(): Int {
            need(1)
            return bytes[pos++].toInt() and 0xFF
        }
        fun u16(): Int = (u8() shl 8) or u8()
        fun i32(): Int = (u8() shl 24) or (u8() shl 16) or (u8() shl 8) or u8()
        fun i64(): Long {
            var v = 0L
            for (i in 0 until 8) v = (v shl 8) or u8().toLong()
            return v
        }
        fun bool(): Boolean = when (u8()) {
            0 -> false
            1 -> true
            else -> throw SyncFormatException("bad-boolean")
        }
        fun raw(n: Int): ByteArray {
            need(n)
            val out = bytes.copyOfRange(pos, pos + n)
            pos += n
            return out
        }
        fun str(): String {
            val n = u16()
            if (n > SyncLimits.MAX_STRING_BYTES) throw SyncFormatException("bad-string")
            val raw = raw(n)
            return decodeUtf8(raw)
        }
    }

    internal fun utf8(v: String): ByteArray {
        try {
            val encoder = Charsets.UTF_8.newEncoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
            val buf = encoder.encode(java.nio.CharBuffer.wrap(v))
            val out = ByteArray(buf.remaining())
            buf.get(out)
            return out
        } catch (e: CharacterCodingException) {
            throw SyncFormatException("bad-string")
        }
    }

    internal fun decodeUtf8(raw: ByteArray): String {
        try {
            val decoder = Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
            return decoder.decode(ByteBuffer.wrap(raw)).toString()
        } catch (e: CharacterCodingException) {
            throw SyncFormatException("bad-string")
        }
    }
}
