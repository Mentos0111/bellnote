package com.bellnote.sync

import java.security.SecureRandom

/**
 * 跨设备同步的纯 JVM 数据模型（不依赖 android.* / org.json），
 * 这样合并数学与文件格式可以在电脑上直接跑单测。
 *
 * 一条待办 = 一串因果版本（[SyncVersion]）。每个版本都是「整条记录」的快照，
 * 带设备号 + 该设备单调递增的序号 + 因果版本向量。
 */

/** 限制值。超限一律拒绝，不截断，不部分导入。 */
object SyncLimits {
    const val MAX_TITLE_CHARS = 200
    const val MAX_NOTE_CHARS = 4096
    const val MAX_STRING_BYTES = 16384

    /** 2000-01-01T00:00:00Z ～ 2100-01-01T00:00:00Z，挡掉明显坏掉的时间。 */
    const val MIN_START_MILLIS = 946_684_800_000L
    const val MAX_START_MILLIS = 4_102_444_800_000L

    /** 1 分钟 ～ 366 天。 */
    const val MAX_DURATION_MINUTES = 366 * 24 * 60

    const val MAX_VECTOR_CLOCKS = 256
    const val MAX_VERSIONS = 50_000

    const val MAX_SNAPSHOT_BYTES = 4 * 1024 * 1024
    const val MAX_COMPRESSED_BYTES = 2 * 1024 * 1024
    const val HEADER_BYTES = 26
    const val MAX_PACKAGE_BYTES = MAX_COMPRESSED_BYTES + HEADER_BYTES
}

/** 格式/校验错误。code 只用于界面和回执，绝不包含待办正文或钥匙。 */
class SyncFormatException(val code: String, message: String = code) : Exception(message)

/**
 * 本地写账被同步层拒绝（冲突未选 / 版本写入失败）。
 * TodoStore 会回滚自己的账本事务并把它抛给调用处，由界面/收件处给出明确提示（H3 / M5）。
 */
class SyncWriteRejectedException(val code: String) : Exception(code)

/** 一条待办在某个版本里的全部可同步字段。来源、eventId、日历账号不在此列。 */
data class TodoContent(
    val title: String,
    val startMillis: Long,
    val durationMinutes: Int,
    val note: String?,
    val repeat: String,
    val present: Boolean = true
) {
    /** 规范化：标题去首尾空白、空备注视为没有。 */
    fun normalized(): TodoContent =
        copy(title = title.trim(), note = note?.takeIf { it.isNotEmpty() })

    /** 转成纯文本（崩溃日志/回执都不该用；只用于比较与界面展示）。 */
    override fun toString(): String =
        if (!present) "TOMBSTONE" else "TodoContent(present=true)"

    companion object {
        val TOMBSTONE = TodoContent("", 0L, 0, null, "NONE", false)

        fun of(
            title: String,
            startMillis: Long,
            durationMinutes: Int,
            note: String?,
            repeat: String,
            present: Boolean = true
        ): TodoContent = TodoContent(title, startMillis, durationMinutes, note, repeat, present).normalized()
    }
}

/**
 * 删除（墓碑）内容构造（B1）。
 *
 * 账本里可能有开启同步之前就存进去的超长标题 / 超长备注（原本合法）。删除时不能让这些大字段
 * 把墓碑校验卡死：备注丢掉，标题按同步上限截短，时间/时长/重复不合法就归零；但尽量保留
 * 「标题 + 开始时间」这份首次 exact 匹配用的合法元数据。这样长内容条目也能删得掉。
 */
object Tombstone {
    fun of(old: TodoContent): TodoContent {
        val t = old.normalized()
        val title = t.title.replace("\u0000", "").take(SyncLimits.MAX_TITLE_CHARS).trim()
        val start = if (t.startMillis in SyncLimits.MIN_START_MILLIS..SyncLimits.MAX_START_MILLIS) t.startMillis else 0L
        val duration = if (t.durationMinutes in 1..SyncLimits.MAX_DURATION_MINUTES) t.durationMinutes else 0
        val repeat = if (t.repeat in SyncValidate.REPEATS) t.repeat else "NONE"
        return TodoContent(title, start, duration, null, repeat, false)
    }
}

/** 一个整条版本。key = deviceId + ":" + seq 全局唯一。 */
data class SyncVersion(
    val todoId: String,
    val deviceId: String,
    val seq: Long,
    val vector: Map<String, Long>,
    val content: TodoContent
) {
    val key: String get() = "$deviceId:$seq"

    fun withTodoId(id: String): SyncVersion = copy(todoId = id)

    /** 防止 toString 把正文带进日志。 */
    override fun toString(): String =
        "SyncVersion(todoId=$todoId, deviceId=$deviceId, seq=$seq, present=${content.present})"
}

/** 版本向量的读写：本地 SQLite 里存成一段紧凑文本，keys 用 32 位十六进制设备号。 */
object VectorCodec {
    fun encode(vector: Map<String, Long>): String =
        vector.entries.sortedBy { it.key }.joinToString(",") { "${it.key}:${it.value}" }

    fun decode(raw: String?): Map<String, Long> {
        val text = raw?.trim().orEmpty()
        if (text.isEmpty()) return emptyMap()
        val out = LinkedHashMap<String, Long>()
        for (part in text.split(',')) {
            val idx = part.indexOf(':')
            if (idx <= 0 || idx == part.length - 1) throw SyncFormatException("bad-vector", "vector format")
            val key = part.substring(0, idx)
            val value = part.substring(idx + 1).toLongOrNull()
                ?: throw SyncFormatException("bad-vector", "vector value")
            if (!SyncIds.isHexId(key) || value < 0) throw SyncFormatException("bad-vector", "vector entry")
            if (out.containsKey(key)) throw SyncFormatException("bad-vector", "duplicate device")
            out[key] = value
        }
        return out
    }
}

/** 字段校验：一份坏数据宁可直接拒绝，也不写账本。错误信息不带字段内容。 */
object SyncValidate {
    val REPEATS = setOf("NONE", "DAILY", "WEEKLY", "MONTHLY", "YEARLY")

    fun content(content: TodoContent): String? {
        val title = content.title
        if (title.length > SyncLimits.MAX_TITLE_CHARS) return "bad-title"
        if (title != title.trim()) return "bad-title"
        if (title.any { it == '\u0000' }) return "bad-title"
        val note = content.note
        if (note != null) {
            if (note.length > SyncLimits.MAX_NOTE_CHARS) return "bad-note"
            if (note.any { it == '\u0000' }) return "bad-note"
        }
        if (content.repeat !in REPEATS) return "bad-repeat"
        if (content.present) {
            if (title.isBlank()) return "bad-title"
            if (content.startMillis !in SyncLimits.MIN_START_MILLIS..SyncLimits.MAX_START_MILLIS) return "bad-start"
            if (content.durationMinutes < 1 || content.durationMinutes > SyncLimits.MAX_DURATION_MINUTES) {
                return "bad-duration"
            }
            return null
        }
        // 墓碑（present=false）保留被删那一条的原字段：首次相遇时才能按「标题 + 开始时间」exact 口径
        // 认成同一条（M6），不会因为旧墓碑没带标题而让对方的旧版本复活。也允许零值的老式空墓碑。
        if (content.startMillis != 0L &&
            content.startMillis !in SyncLimits.MIN_START_MILLIS..SyncLimits.MAX_START_MILLIS
        ) return "bad-start"
        if (content.durationMinutes < 0 || content.durationMinutes > SyncLimits.MAX_DURATION_MINUTES) {
            return "bad-duration"
        }
        return null
    }

    fun version(version: SyncVersion): String? {
        if (!SyncIds.isHexId(version.todoId)) return "bad-todo-id"
        if (!SyncIds.isHexId(version.deviceId)) return "bad-device-id"
        if (version.seq <= 0) return "bad-seq"
        val vector = version.vector
        if (vector.isEmpty() || vector.size > SyncLimits.MAX_VECTOR_CLOCKS) return "bad-vector"
        for ((device, seq) in vector) {
            if (!SyncIds.isHexId(device)) return "bad-vector"
            if (seq <= 0) return "bad-vector"
        }
        val own = vector[version.deviceId] ?: return "bad-vector"
        if (own < version.seq) return "bad-vector"
        return content(version.content)
    }

    fun versions(list: List<SyncVersion>): String? {
        if (list.size > SyncLimits.MAX_VERSIONS) return "too-many-versions"
        val keys = HashSet<String>()
        for (v in list) {
            version(v)?.let { return it }
            if (!keys.add(v.key)) return "duplicate-version"
            if (v.content.present && v.content.title.toByteArray(Charsets.UTF_8).size > SyncLimits.MAX_STRING_BYTES) {
                return "bad-title"
            }
            val note = v.content.note
            if (note != null && note.toByteArray(Charsets.UTF_8).size > SyncLimits.MAX_STRING_BYTES) return "bad-note"
        }
        return null
    }
}

/** 随机编号：稳定全局待办号、设备号、空间号都用 128 位随机十六进制。 */
object SyncIds {
    private const val HEX = "0123456789abcdef"

    fun hex(bytes: ByteArray): String {
        val out = StringBuilder(bytes.size * 2)
        for (b in bytes) {
            val v = b.toInt() and 0xFF
            out.append(HEX[v ushr 4]).append(HEX[v and 0x0F])
        }
        return out.toString()
    }

    fun fromHex(text: String): ByteArray? {
        if (text.length % 2 != 0) return null
        val out = ByteArray(text.length / 2)
        for (i in out.indices) {
            val hi = Character.digit(text[i * 2], 16)
            val lo = Character.digit(text[i * 2 + 1], 16)
            if (hi < 0 || lo < 0) return null
            out[i] = ((hi shl 4) or lo).toByte()
        }
        return out
    }

    fun isHexId(raw: String): Boolean =
        raw.length == 32 && raw.all { it in '0'..'9' || it in 'a'..'f' }

    fun newId(random: SecureRandom = SecureRandom()): String {
        val bytes = ByteArray(16)
        random.nextBytes(bytes)
        return hex(bytes)
    }
}
