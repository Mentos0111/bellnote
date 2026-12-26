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
 *
 * v1：只有 Bellnote 账本字段（标题/开始/时长/备注/重复/存在）。
 * v2：在 v1 每条记录的末尾追加系统日历字段（kind/全天/地点/原始 RRULE/原始 DURATION/只读/归属设备）。
 * 只要整份快照全是纯 Bellnote 内容就仍编 v1（老 App 也能读、Bellnote-only 行为逐字节不变）；
 * 有任何日历记录才编 v2。解码同时接受 v1（全部按 Bellnote 默认值）与 v2。
 */
object SyncSnapshot {

    private val MAGIC = "BNSNAP01".toByteArray(Charsets.US_ASCII)
    const val FORMAT_VERSION = 1
    const val FORMAT_VERSION_V2 = 2
    /** v3 = v2 的版本记录 + 末尾一个「空间文档」字符串（设备/角色/空间名/每条事项同步设置），不含待办正文。 */
    const val FORMAT_VERSION_V3 = 3
    /**
     * v4 = v2 的版本记录 + 末尾「空间文档」的 i32 长度 + 原始 UTF-8 字节。
     * 空间文档不再受 u16 字符串 16KB 上限；小文档仍编 v3，尽量让旧客户端直接能读。
     */
    const val FORMAT_VERSION_V4 = 4

    /**
     * 旧签名（不带空间文档）：保持 v1/v2 逐字节兼容。
     * 带 [doc] 时只在新格式需要（有空间文档）才编 v3。
     */
    fun encode(versions: List<SyncVersion>, doc: SpaceDoc? = null): ByteArray {
        val sorted = versions.sortedWith(compareBy({ it.todoId }, { it.deviceId }, { it.seq }))
        SyncValidate.versions(sorted)?.let { throw SyncFormatException(it, "invalid snapshot: $it") }
        val docText = doc?.let { SpaceDocCodec.encode(it) }
        val docBytes = docText?.let { utf8(it) }
        val format = when {
            doc == null -> if (sorted.all { isV1Content(it.content) }) FORMAT_VERSION else FORMAT_VERSION_V2
            docBytes!!.size > SyncLimits.MAX_STRING_BYTES -> FORMAT_VERSION_V4
            else -> FORMAT_VERSION_V3
        }
        val sink = Sink()
        sink.raw(MAGIC)
        sink.u8(format)
        sink.i32(sorted.size)
        var prev: SyncVersion? = null
        for (v in sorted) {
            val p = prev
            if (p != null && compareVersion(p, v) >= 0) {
                throw SyncFormatException("bad-order", "versions must be unique and sorted")
            }
            writeVersion(sink, v, format)
            prev = v
        }
        if (format == FORMAT_VERSION_V3) {
            sink.str(docText!!)
        } else if (format == FORMAT_VERSION_V4) {
            val bytes = docBytes!!
            if (bytes.size > SyncLimits.MAX_SNAPSHOT_BYTES) throw SyncFormatException("too-large")
            sink.i32(bytes.size)
            sink.raw(bytes)
        }
        val out = sink.toByteArray()
        if (out.size > SyncLimits.MAX_SNAPSHOT_BYTES) throw SyncFormatException("too-large")
        return out
    }

    /** 解出「版本 + 随包空间文档」；v1/v2 的文档为 null。 */
    fun decodeWithDoc(bytes: ByteArray): Pair<List<SyncVersion>, SpaceDoc?> {
        if (bytes.size > SyncLimits.MAX_SNAPSHOT_BYTES) throw SyncFormatException("too-large")
        val src = Source(bytes)
        val magic = src.raw(MAGIC.size)
        if (!magic.contentEquals(MAGIC)) throw SyncFormatException("bad-magic")
        val version = src.u8()
        if (version != FORMAT_VERSION && version != FORMAT_VERSION_V2 &&
            version != FORMAT_VERSION_V3 && version != FORMAT_VERSION_V4
        ) {
            throw SyncFormatException("bad-version")
        }
        val count = src.i32()
        if (count < 0 || count > SyncLimits.MAX_VERSIONS) throw SyncFormatException("bad-count")
        val out = ArrayList<SyncVersion>(minOf(count, 4096))
        val keys = HashSet<String>()
        var prev: SyncVersion? = null
        val versionFormat = if (version == FORMAT_VERSION_V3 || version == FORMAT_VERSION_V4) {
            FORMAT_VERSION_V2
        } else {
            version
        }
        for (i in 0 until count) {
            val v = readVersion(src, versionFormat)
            SyncValidate.version(v)?.let { throw SyncFormatException(it, "invalid version: $it") }
            val p = prev
            if (p != null && compareVersion(p, v) >= 0) throw SyncFormatException("bad-order")
            if (!keys.add(v.key)) throw SyncFormatException("duplicate-version")
            out.add(v)
            prev = v
        }
        var doc: SpaceDoc? = null
        if (version == FORMAT_VERSION_V3 || version == FORMAT_VERSION_V4) {
            val raw = if (version == FORMAT_VERSION_V3) {
                src.str()
            } else {
                val n = src.i32()
                if (n < 0 || n > SyncLimits.MAX_SNAPSHOT_BYTES) throw SyncFormatException("bad-space-doc")
                decodeUtf8(src.raw(n))
            }
            doc = SpaceDocCodec.decode(raw) ?: throw SyncFormatException("bad-space-doc")
            if (doc.ownerDevice.isNotEmpty() && !SyncIds.isHexId(doc.ownerDevice)) throw SyncFormatException("bad-space-doc")
            for (d in doc.devices) if (!SyncIds.isHexId(d.deviceId)) throw SyncFormatException("bad-space-doc")
            for (id in doc.events.keys) if (!SyncIds.isHexId(id)) throw SyncFormatException("bad-space-doc")
        }
        if (src.remaining() != 0) throw SyncFormatException("trailing-bytes")
        return out to doc
    }

    private fun isV1Content(c: TodoContent): Boolean =
        c.kind == TodoContent.KIND_BELLNOTE && !c.allDay && c.location == null && c.rrule == null &&
            c.durationRaw == null && !c.readOnly && c.ownerDevice.isEmpty()

    /** 解出全部版本（忽略随包空间文档；要一起拿用 [decodeWithDoc]）。 */
    fun decode(bytes: ByteArray): List<SyncVersion> = decodeWithDoc(bytes).first

    /** 只读快照的格式版本（1 / 2），给兼容性测试用。 */
    fun formatVersionOf(bytes: ByteArray): Int {
        if (bytes.size < MAGIC.size + 1 || !bytes.copyOfRange(0, MAGIC.size).contentEquals(MAGIC)) {
            throw SyncFormatException("bad-magic")
        }
        return bytes[MAGIC.size].toInt() and 0xFF
    }

    private fun compareVersion(a: SyncVersion, b: SyncVersion): Int {
        val c1 = a.todoId.compareTo(b.todoId)
        if (c1 != 0) return c1
        val c2 = a.deviceId.compareTo(b.deviceId)
        if (c2 != 0) return c2
        return a.seq.compareTo(b.seq)
    }

    private fun writeVersion(sink: Sink, v: SyncVersion, format: Int) {
        sink.str(v.todoId)
        sink.str(v.deviceId)
        sink.i64(v.seq)
        sink.u16(v.vector.size)
        for ((device, seq) in v.vector.entries.sortedBy { it.key }) {
            sink.str(device)
            sink.i64(seq)
        }
        val c = v.content
        sink.bool(c.present)
        sink.str(c.title)
        sink.i64(c.startMillis)
        sink.i32(c.durationMinutes)
        val note = c.note
        sink.bool(note != null)
        if (note != null) sink.str(note)
        sink.str(c.repeat)
        if (format != FORMAT_VERSION) {
            sink.str(c.kind)
            sink.bool(c.allDay)
            sink.bool(c.location != null)
            if (c.location != null) sink.str(c.location)
            sink.bool(c.rrule != null)
            if (c.rrule != null) sink.str(c.rrule)
            sink.bool(c.durationRaw != null)
            if (c.durationRaw != null) sink.str(c.durationRaw)
            sink.bool(c.readOnly)
            sink.str(c.ownerDevice)
        }
    }

    private fun readVersion(src: Source, format: Int): SyncVersion {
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
        if (format == FORMAT_VERSION) {
            return SyncVersion(todoId, deviceId, seq, vector, TodoContent(title, start, duration, note, repeat, present))
        }
        val kind = src.str()
        val allDay = src.bool()
        val location = if (src.bool()) src.str() else null
        val rrule = if (src.bool()) src.str() else null
        val durationRaw = if (src.bool()) src.str() else null
        val readOnly = src.bool()
        val ownerDevice = src.str()
        return SyncVersion(
            todoId, deviceId, seq, vector,
            TodoContent(
                title, start, duration, note, repeat, present,
                kind = kind, allDay = allDay, location = location, rrule = rrule,
                durationRaw = durationRaw, readOnly = readOnly, ownerDevice = ownerDevice
            )
        )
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

/**
 * 两台设备共用的「内容状态指纹」：忽略各机自己的 publisher 和 lastSyncAt，只比较真正的同步内容。
 * 收到快照时必须用同一归一化口径（不能直接 sha256 原始字节，因为原始字节里的 pub= 是发送方）。
 */
object SyncStateDigest {
    fun normalizedDoc(doc: SpaceDoc?): SpaceDoc? = doc?.copy(
        publisher = "",
        devices = doc.devices.map { it.copy(lastSyncAt = 0L) }
    )

    fun of(versions: List<SyncVersion>, doc: SpaceDoc?): String =
        SyncDigest.sha256Hex(SyncSnapshot.encode(versions, normalizedDoc(doc)))

    fun ofSnapshot(snapshotBytes: ByteArray): String {
        val (versions, doc) = SyncSnapshot.decodeWithDoc(snapshotBytes)
        return of(versions, doc)
    }
}
