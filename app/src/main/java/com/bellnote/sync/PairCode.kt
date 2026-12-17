package com.bellnote.sync

import com.bellnote.util.NtfyEndpoint
import java.io.ByteArrayOutputStream
import java.security.SecureRandom
import java.util.Base64
import java.util.zip.CRC32

/**
 * 一个同步空间（新建时生成，或从配对码解出来）。
 *
 * 配对码 = 钥匙本身。里面装着：格式版本、ntfy 服务器地址、空间号、专用主题、256 位随机主钥匙。
 * 编码后是一串可复制的文本（"BNSYNC1." 开头），不写日志、不往系统分享里默认塞提示。
 */
data class SyncSpace(
    val server: String,
    val spaceId: String,
    val topic: String,
    /** 主钥匙的 Base64（URL-safe，无填充）。不进日志。 */
    val keyBase64: String,
    /** 同步范围：配对码带着走，加入端跟随。默认仅 Bellnote。 */
    val scope: SyncScope = SyncScope.BELLNOTE
) {
    fun keyBytes(): ByteArray = Base64.getUrlDecoder().decode(keyBase64)
}

object PairCode {
    const val PREFIX = "BNSYNC1."
    private val MAGIC = "BNPK".toByteArray(Charsets.US_ASCII)
    const val FORMAT_VERSION = 1
    const val FORMAT_VERSION_V2 = 2
    const val V2_SCOPE_BELLNOTE = 0
    const val V2_SCOPE_ALL_CALENDAR = 1
    private const val KEY_BYTES = 32
    private const val MAX_SERVER_BYTES = 512
    private const val MAX_TOPIC_CHARS = 64
    /** 只接受本 App 生成的专用随机主题（不破坏旧码：旧版 newSpace 生成的就是这个形状）。 */
    private val TOPIC_RE = Regex("^bellnote-sync-[0-9a-f]{32}$")

    /** 生成一个全新的空间：空间号 / 主题 / 钥匙都是各自独立的 SecureRandom 随机值。 */
    fun newSpace(
        server: String = NtfyEndpoint.DEFAULT,
        avoidTopics: Set<String> = emptySet(),
        random: SecureRandom = SecureRandom(),
        scope: SyncScope = SyncScope.BELLNOTE
    ): SyncSpace {
        val check = NtfyEndpoint.check(server)
        if (!check.ok) throw SyncFormatException("bad-server")
        var topic = ""
        do {
            val topicBytes = ByteArray(16)
            random.nextBytes(topicBytes)
            topic = "bellnote-sync-" + SyncIds.hex(topicBytes)
        } while (topic in avoidTopics)
        val key = ByteArray(KEY_BYTES)
        random.nextBytes(key)
        val spaceId = SyncIds.newId(random)
        return SyncSpace(
            server = check.normalized,
            spaceId = spaceId,
            topic = topic,
            keyBase64 = Base64.getUrlEncoder().withoutPadding().encodeToString(key),
            scope = scope
        )
    }

    fun encode(space: SyncSpace): String {
        val check = NtfyEndpoint.check(space.server)
        if (!check.ok || check.normalized != space.server) throw SyncFormatException("bad-server")
        if (!SyncIds.isHexId(space.spaceId)) throw SyncFormatException("bad-space")
        if (!TOPIC_RE.matches(space.topic)) throw SyncFormatException("bad-topic")
        val key = try {
            space.keyBytes()
        } catch (e: Exception) {
            throw SyncFormatException("bad-key")
        }
        if (key.size != KEY_BYTES) throw SyncFormatException("bad-key")

        val body = ByteArrayOutputStream()
        body.write(MAGIC)
        // 仅 Bellnote 仍编 v1，逐字节与旧版一致（旧 App 能继续加入）；带系统日历才用 v2 多写一位范围。
        val version = if (space.scope == SyncScope.BELLNOTE) FORMAT_VERSION else FORMAT_VERSION_V2
        body.write(version)
        writeStr(body, space.server)
        writeStr(body, space.spaceId)
        writeStr(body, space.topic)
        body.write(key)
        if (version == FORMAT_VERSION_V2) {
            body.write(if (space.scope == SyncScope.ALL_CALENDAR) V2_SCOPE_ALL_CALENDAR else V2_SCOPE_BELLNOTE)
        }
        val payload = body.toByteArray()
        val crc = CRC32().apply { update(payload) }.value
        val withCrc = ByteArray(payload.size + 4)
        System.arraycopy(payload, 0, withCrc, 0, payload.size)
        withCrc[payload.size] = (crc ushr 24).toByte()
        withCrc[payload.size + 1] = (crc ushr 16).toByte()
        withCrc[payload.size + 2] = (crc ushr 8).toByte()
        withCrc[payload.size + 3] = crc.toByte()
        return PREFIX + Base64.getUrlEncoder().withoutPadding().encodeToString(withCrc)
    }

    fun decode(raw: String): SyncSpace {
        val text = raw.trim().filterNot { it.isWhitespace() }
        if (!text.startsWith(PREFIX)) throw SyncFormatException("bad-pair-code")
        val encoded = text.substring(PREFIX.length)
        if (encoded.isEmpty() || encoded.length > 4096) throw SyncFormatException("bad-pair-code")
        val bytes = try {
            Base64.getUrlDecoder().decode(padBase64(encoded))
        } catch (e: Exception) {
            // 也容忍标准 Base64 的 + /
            try {
                Base64.getDecoder().decode(padBase64(encoded))
            } catch (e2: Exception) {
                throw SyncFormatException("bad-pair-code")
            }
        }
        if (bytes.size < MAGIC.size + 1 + 4) throw SyncFormatException("bad-pair-code")
        val payload = bytes.copyOfRange(0, bytes.size - 4)
        val expected = ((bytes[bytes.size - 4].toLong() and 0xFF) shl 24) or
            ((bytes[bytes.size - 3].toLong() and 0xFF) shl 16) or
            ((bytes[bytes.size - 2].toLong() and 0xFF) shl 8) or
            (bytes[bytes.size - 1].toLong() and 0xFF)
        val actual = CRC32().apply { update(payload) }.value
        if (expected != actual) throw SyncFormatException("bad-pair-code")

        val src = Reader(payload)
        if (!src.raw(MAGIC.size).contentEquals(MAGIC)) throw SyncFormatException("bad-pair-code")
        val version = src.u8()
        if (version != FORMAT_VERSION && version != FORMAT_VERSION_V2) throw SyncFormatException("bad-version")
        val server = src.str(MAX_SERVER_BYTES)
        val spaceId = src.str(64)
        val topic = src.str(MAX_TOPIC_CHARS)
        val key = src.raw(KEY_BYTES)
        val scope = if (version == FORMAT_VERSION) {
            SyncScope.BELLNOTE
        } else {
            when (src.u8()) {
                V2_SCOPE_BELLNOTE -> SyncScope.BELLNOTE
                V2_SCOPE_ALL_CALENDAR -> SyncScope.ALL_CALENDAR
                else -> throw SyncFormatException("bad-scope")
            }
        }
        if (src.remaining() != 0) throw SyncFormatException("bad-pair-code")
        val check = NtfyEndpoint.check(server)
        if (!check.ok) throw SyncFormatException("bad-server")
        if (check.normalized != server) throw SyncFormatException("bad-server")
        if (!SyncIds.isHexId(spaceId)) throw SyncFormatException("bad-pair-code")
        if (!TOPIC_RE.matches(topic)) throw SyncFormatException("bad-topic")
        return SyncSpace(server, spaceId, topic, Base64.getUrlEncoder().withoutPadding().encodeToString(key), scope)
    }

    private fun padBase64(s: String): String {
        val mod = s.length % 4
        return if (mod == 0) s else s + "=".repeat(4 - mod)
    }

    private fun writeStr(out: ByteArrayOutputStream, s: String) {
        val b = SyncSnapshot.utf8(s)
        if (b.size > 0xFFFF) throw SyncFormatException("bad-string")
        out.write((b.size ushr 8) and 0xFF)
        out.write(b.size and 0xFF)
        out.write(b)
    }

    private class Reader(private val bytes: ByteArray) {
        private var pos = 0
        fun remaining(): Int = bytes.size - pos
        fun raw(n: Int): ByteArray {
            if (n < 0 || remaining() < n) throw SyncFormatException("bad-pair-code")
            val out = bytes.copyOfRange(pos, pos + n)
            pos += n
            return out
        }
        fun u8(): Int = raw(1)[0].toInt() and 0xFF
        fun str(maxBytes: Int): String {
            val n = (u8() shl 8) or u8()
            if (n > maxBytes) throw SyncFormatException("bad-pair-code")
            return SyncSnapshot.decodeUtf8(raw(n))
        }
    }
}

/**
 * 本机 SharedPreferences 里存的原始字段 → SyncSpace（纯 JVM，方便测「新建 all_calendar → 保存 → 读回 → pairCode」）。
 * B1：还原时必须把已存 scope 一起放回 SyncSpace，否则 PairCode.encode 会退回 v1（丢范围）。
 */
object SyncSpaceStore {
    fun restore(
        server: String?,
        spaceId: String?,
        topic: String?,
        keyBase64: String?,
        scopeWire: String?
    ): SyncSpace? {
        if (server.isNullOrEmpty() || spaceId.isNullOrEmpty() || topic.isNullOrEmpty() || keyBase64.isNullOrEmpty()) {
            return null
        }
        return try {
            SyncSpace(server, spaceId, topic, keyBase64, SyncScope.fromWire(scopeWire) ?: SyncScope.BELLNOTE)
        } catch (e: Exception) {
            null
        }
    }
}
