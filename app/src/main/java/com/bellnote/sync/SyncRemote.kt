package com.bellnote.sync

import android.content.Context
import android.util.Log
import com.bellnote.parser.MiniJson
import com.bellnote.util.NtfyEndpoint
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.Base64
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 联网中转层（ntfy 专用随机主题）。**只搬密文**：SyncEngine.exportPackage().bytes 本身已经是
 * 压缩 + AES-256-GCM 的 BNSYNC01 包，这里只把它切成 <4KB 的文本封套分片；标题 / 备注 / 钥匙
 * 不会出现在封套里，主题名也不进日志。
 *
 * 协议（纯 JVM，可单测）：
 *   一行一片的文本  BNSYNC-N1|<snapshotId 32hex>|<index>|<total>|<totalB64Len>|<base64url 密文片段>
 *   - 快照 = 一次 exportPackage 的全部密文；snapshotId 每次随机 32hex；
 *   - 每片 UTF-8 body 必须 < 4KB（实测上限 MAX_HTTP_BODY_BYTES）；
 *   - 收端按 snapshotId 分组：缺片 / 重号不同内容 / 未知版本 / 超长 → 整组忽略；
 *   - 组齐后拼回密文 → 走既有 SyncCrypto.decrypt → SyncSnapshot.decode → SyncEngine.inspectImport/applyImport。
 */
data class SyncChunk(
    val snapshotId: String,
    val index: Int,
    val total: Int,
    val totalLength: Int,
    val payload: String
)

/** 传输层失败（带机器码，不带 URL / 主题 / 正文）。 */
class SyncWireException(val reason: String) : Exception(reason)

/** ntfy 的一条消息（只带 id / 服务器时间 / 我们协议正文；其它字段不落日志）。 */
data class SyncRemoteMessage(val id: String, val timeSeconds: Long, val body: String)

/** 纯接口：便于 JVM 假服务器测试；Android 用 [NtfySyncWire]。 */
interface SyncWire {
    /** sinceSeconds=0 表示第一次拉全部缓存；否则只拉该服务器时间之后的缓存（实现可留安全重叠）。 */
    fun fetchMessages(sinceSeconds: Long): List<SyncRemoteMessage>
    fun publish(body: String): Boolean
}

object SyncEnvelope {
    const val MAGIC = "BNSYNC-N1"
    const val PROTOCOL_VERSION = 1

    /** 每片整个 HTTP body 的硬上限（< 4KB，留余量给 ntfy 自己的处理）。 */
    const val MAX_HTTP_BODY_BYTES = 3800

    /** 每片 base64url 片段的最大字符数（~3.6KB）。 */
    const val MAX_CHUNK_CHARS = 3600

    /** 联网中转的整包密文上限：比离线包（2MB）小得多，免得一个快照要发几百片。 */
    const val MAX_NET_PACKAGE_BYTES = 64 * 1024
    const val MAX_NET_CHUNKS = 256
    const val MAX_NET_B64_CHARS = ((MAX_NET_PACKAGE_BYTES + 2) / 3) * 4

    /** 一次拉取最多读的响应字节 / 只认多少条消息。增量游标下一般只有几片；首轮全缓存多留些余量。 */
    const val MAX_FETCH_BYTES = 4_000_000
    const val MAX_FETCH_MESSAGES = 2000

    private val B64_CHAR = Regex("^[A-Za-z0-9_-]+$")

    fun pack(packageBytes: ByteArray, snapshotId: String = SyncIds.newId()): List<String> {
        if (!SyncIds.isHexId(snapshotId)) throw SyncFormatException("bad-snapshot-id")
        if (packageBytes.isEmpty()) throw SyncFormatException("empty-snapshot")
        if (packageBytes.size > MAX_NET_PACKAGE_BYTES) throw SyncFormatException("too-large-network")
        val b64 = Base64.getUrlEncoder().withoutPadding().encodeToString(packageBytes)
        val total = (b64.length + MAX_CHUNK_CHARS - 1) / MAX_CHUNK_CHARS
        if (total < 1 || total > MAX_NET_CHUNKS) throw SyncFormatException("too-large-network")
        val out = ArrayList<String>(total)
        for (i in 0 until total) {
            val start = i * MAX_CHUNK_CHARS
            val end = minOf(b64.length, start + MAX_CHUNK_CHARS)
            val part = b64.substring(start, end)
            val line = "$MAGIC|$snapshotId|$i|$total|${b64.length}|$part"
            if (line.toByteArray(Charsets.UTF_8).size >= MAX_HTTP_BODY_BYTES) {
                throw SyncFormatException("chunk-too-large")
            }
            out.add(line)
        }
        return out
    }

    /** 不是我们的封套 / 坏格式 → null（安全忽略）。 */
    fun parse(body: String): SyncChunk? {
        val s = body.trim()
        if (!s.startsWith("$MAGIC|")) return null
        val p = s.split('|')
        if (p.size != 6 || p[0] != MAGIC) return null
        val snapshotId = p[1]
        if (!SyncIds.isHexId(snapshotId)) return null
        val index = p[2].toIntOrNull() ?: return null
        val total = p[3].toIntOrNull() ?: return null
        val totalLength = p[4].toIntOrNull() ?: return null
        val payload = p[5]
        if (total < 1 || total > MAX_NET_CHUNKS) return null
        if (index < 0 || index >= total) return null
        if (totalLength < 1 || totalLength > MAX_NET_B64_CHARS) return null
        if (payload.isEmpty() || payload.length > MAX_CHUNK_CHARS) return null
        if (!B64_CHAR.matches(payload)) return null
        return SyncChunk(snapshotId, index, total, totalLength, payload)
    }
}

/**
 * 按 snapshotId 组包：只交出「完整、无冲突重复、序号不重不漏、长度一致、base64 能解」的快照。
 * 缺片 / 重号不同内容 / 长度不符 / 超限 → 该组毒化，永不交出。
 */
class SyncEnvelopeGrouper(private val maxGroups: Int = 64) {
    private class Group(val total: Int, val totalLength: Int) {
        val parts = arrayOfNulls<String>(total)
        var count = 0
        var poisoned = false
        var earliestTimeSeconds: Long = Long.MAX_VALUE
    }

    /** 只放「还没拼齐」的组；凑齐/毒化就移出，所以完整快照再多也不占名额、不会被静默丢弃。 */
    private val groups = LinkedHashMap<String, Group>()
    private val completed = LinkedHashMap<String, ByteArray>()

    /**
     * 返回「刚好凑齐」的 snapshotId；否则 null。
     * @param timeSeconds ntfy 服务器时间；只用来在没拼齐时让增量游标退回（缺片下一轮还能补）。
     */
    fun offer(body: String, timeSeconds: Long = 0L): String? {
        val c = SyncEnvelope.parse(body) ?: return null
        if (completed.containsKey(c.snapshotId)) return null
        var g = groups[c.snapshotId]
        if (g == null) {
            if (groups.size >= maxGroups) {
                // 只淘汰最老的不完整组，让新的快照有机会进来；已完成快照不受影响。
                val oldest = groups.keys.firstOrNull() ?: return null
                groups.remove(oldest)
            }
            g = Group(c.total, c.totalLength)
            groups[c.snapshotId] = g
        }
        if (timeSeconds > 0L) g.earliestTimeSeconds = minOf(g.earliestTimeSeconds, timeSeconds)
        if (g.total != c.total || g.totalLength != c.totalLength) {
            g.poisoned = true
            groups.remove(c.snapshotId)
            return null
        }
        val prev = g.parts[c.index]
        if (prev != null) {
            if (prev != c.payload) {
                g.poisoned = true
                groups.remove(c.snapshotId)
            }
            return null
        }
        g.parts[c.index] = c.payload
        g.count++
        if (g.poisoned || g.count != g.total) return null
        val joined = StringBuilder(g.totalLength)
        for (p in g.parts) {
            if (p == null) return null
            joined.append(p)
        }
        if (joined.length != g.totalLength) {
            g.poisoned = true
            groups.remove(c.snapshotId)
            return null
        }
        val bytes = try {
            Base64.getUrlDecoder().decode(joined.toString())
        } catch (e: Exception) {
            g.poisoned = true
            groups.remove(c.snapshotId)
            return null
        }
        if (bytes.isEmpty() || bytes.size > SyncEnvelope.MAX_NET_PACKAGE_BYTES) {
            g.poisoned = true
            groups.remove(c.snapshotId)
            return null
        }
        completed[c.snapshotId] = bytes
        groups.remove(c.snapshotId)
        return c.snapshotId
    }

    fun completedSnapshots(): List<Pair<String, ByteArray>> = completed.map { it.key to it.value }

    /**
     * 放弃太老的不完整组：网络失败留下的半包会永远缺片，不能让它把增量游标和响应大小绑住。
     * 最新的完整快照（新 snapshotId）不受影响；之后发送方重发/刷新也会带全量。
     */
    fun dropPendingOlderThan(cutoffSeconds: Long): Int {
        val before = groups.size
        groups.entries.removeAll { (_, g) ->
            g.earliestTimeSeconds != Long.MAX_VALUE && g.earliestTimeSeconds < cutoffSeconds
        }
        return before - groups.size
    }

    /** 还没拼齐的组里最早一条消息的服务器时间；没有则 null。游标不能越过它，否则缺片永远补不回来。 */
    fun pendingMinTimeSeconds(): Long? =
        groups.values.asSequence()
            .filter { !it.poisoned && it.earliestTimeSeconds != Long.MAX_VALUE }
            .map { it.earliestTimeSeconds }
            .minOrNull()

    companion object {
        /** 一次发布的多片在网络抖动下放宽到 10 分钟；超过还没齐就当半包放弃，靠下次完整发布补。 */
        const val PENDING_CHUNK_GRACE_SECONDS = 600L
    }
}

/** 增量拉取的服务器时间游标：首次 all；之后向前重叠 [RemoteSyncTracker.FETCH_OVERLAP_SECONDS]，防同一秒漏边。 */
object SyncCursor {
    fun sinceParam(lastFetchSeconds: Long): String {
        if (lastFetchSeconds <= 0L) return "all"
        return maxOf(1L, lastFetchSeconds - RemoteSyncTracker.FETCH_OVERLAP_SECONDS).toString()
    }

    /** 只往前进；这一批没有服务器时间就保留旧游标（下次仍从旧位置补，不会跳空）。 */
    fun advance(previous: Long, messages: List<SyncRemoteMessage>): Long {
        val newest = messages.maxOfOrNull { it.timeSeconds } ?: 0L
        return if (newest > previous) newest else previous
    }
}

/** ntfy 缓存 NDJSON 的解析：只取 event=message 且 message 以本协议魔数开头的正文。 */
object SyncNdjson {
    fun messages(raw: String): List<SyncRemoteMessage> {
        val out = ArrayList<SyncRemoteMessage>()
        for (line in raw.lineSequence()) {
            if (out.size >= SyncEnvelope.MAX_FETCH_MESSAGES) break
            val t = line.trim()
            if (t.isEmpty() || t[0] != '{') continue
            val v = MiniJson.parse(t) ?: continue
            val fields = MiniJson.flatScalars(v)
            if (fields["event"] != "message") continue
            val msg = fields["message"] ?: continue
            if (!msg.startsWith(SyncEnvelope.MAGIC)) continue
            out.add(
                SyncRemoteMessage(
                    id = fields["id"].orEmpty(),
                    timeSeconds = fields["time"]?.toLongOrNull() ?: 0L,
                    body = msg
                )
            )
        }
        return out
    }

    /** 兼容只关心正文的调用/测试。 */
    fun messageBodies(raw: String): List<String> = messages(raw).map { it.body }
}

/**
 * 已发布摘要 / 已见快照 / 待补发 的状态机（纯 JVM）。
 *
 * 发布规则：本地状态变了、对方的最新包缺本机版本（需要回补），或距上次完整发布超过
 * [REFRESH_INTERVAL_MS]（ntfy 的缓存会过期，活着打开 App 时定期刷新一次），才发自己的整份密文。
 * 收到自己的包、状态相同的包、旧包重放都不会触发回发，所以不会两台机器无限乒乓。
 * 这里不再依赖“把整份缓存都下载来算摘要”——缓存可能比响应上限大，增量游标才是常态读取。
 */
class RemoteSyncTracker(
    publishedDigest: String = "",
    seen: Collection<String> = emptyList(),
    backfillPending: Boolean = false,
    lastPublishedAt: Long = 0L
) {
    private var published: String = publishedDigest
    private val seenIds = LinkedHashSet<String>()
    private var needBackfill: Boolean = backfillPending
    private var lastPublishedAt: Long = lastPublishedAt

    init {
        for (id in seen) if (SyncIds.isHexId(id)) seenIds.add(id)
    }

    fun isNew(snapshotId: String): Boolean = snapshotId !in seenIds

    fun markSeen(snapshotId: String) {
        if (!SyncIds.isHexId(snapshotId)) return
        seenIds.remove(snapshotId)
        seenIds.add(snapshotId)
        while (seenIds.size > MAX_SEEN) {
            val it = seenIds.iterator()
            if (it.hasNext()) {
                it.next()
                it.remove()
            }
        }
    }

    /**
     * 刚应用完一个新快照：
     * - 它的状态摘要 == 本机应用后的状态 → 服务器缓存里已经有这份状态，没必要回发；
     * - 不同 → 对方缺少本机的东西，标一次回补，本轮末尾发。后面若又看到等于本机状态的快照会清掉回补。
     * 注意：这里不改自己的 lastPublishedAt——是否到“一小时刷新”只看本机上次真正发成功的时间；
     * 否则恰好收到一条快过期消息会把刷新钟重置，缓存清掉后可能出现空窗。
     */
    fun onIncomingApplied(snapshotDigest: String, localDigestAfter: String) {
        if (snapshotDigest == localDigestAfter) {
            needBackfill = false
            published = localDigestAfter
        } else {
            needBackfill = true
        }
    }

    /**
     * 是否发整份密文快照。
     * 空/旧 publishedDigest、本机状态变了、需要回补，或刷新间隔到了 → 发；否则不发（不乒乓）。
     * 所有时间只用于“多久刷新一次”的本地调度，不参与并发的因果判定。
     */
    fun shouldPublish(localDigest: String, nowMillis: Long = System.currentTimeMillis()): Boolean =
        localDigest != published ||
            needBackfill ||
            lastPublishedAt <= 0L ||
            nowMillis - lastPublishedAt >= REFRESH_INTERVAL_MS

    /** 必须是在全部片都 2xx 成功之后才调：这时才把这份状态记成「已发布」。 */
    fun onPublished(localDigest: String, snapshotId: String, nowMillis: Long = System.currentTimeMillis()) {
        published = localDigest
        lastPublishedAt = nowMillis
        markSeen(snapshotId)
        needBackfill = false
    }

    fun publishedDigest(): String = published
    fun publishedAt(): Long = lastPublishedAt
    fun seenSnapshotIds(): List<String> = seenIds.toList()
    fun backfillPending(): Boolean = needBackfill

    companion object {
        const val MAX_SEEN = 96

        /** ntfy.sh 默认缓存 12 小时；每 1 小时刷新一次足够让常用设备互相拿到，也不会频繁发。 */
        const val REFRESH_INTERVAL_MS = 60L * 60L * 1000L

        /** 按服务器消息时间取增量时往前重叠，避免同一秒写入/时钟粒度漏掉边界消息；重复靠快照 id 去重。 */
        const val FETCH_OVERLAP_SECONDS = 120L
    }
}

/**
 * 真正打 ntfy 的传输实现（HttpURLConnection，不依赖收件 NtfyFetcher / 不用 NtfySender / 不写 MessageLog）。
 * 只用 SyncSpace 里已存的专用随机 topic 与已通过 NtfyEndpoint.check 的 server；失败只返回机器码。
 */
class NtfySyncWire(private val server: String, private val topic: String) : SyncWire {
    private val topicRegex = Regex("^bellnote-sync-[0-9a-f]{32}$")

    private fun base(): String {
        val check = NtfyEndpoint.check(server)
        if (!check.ok) throw SyncWireException("bad-server")
        if (!topicRegex.matches(topic)) throw SyncWireException("bad-topic")
        return check.normalized.trimEnd('/')
    }

    override fun fetchMessages(sinceSeconds: Long): List<SyncRemoteMessage> {
        val b = base()
        val since = SyncCursor.sinceParam(sinceSeconds)
        var conn: HttpURLConnection? = null
        try {
            conn = (URL("$b/$topic/json?poll=1&since=$since").openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                setRequestProperty("Accept", "application/x-ndjson")
            }
            val code = conn.responseCode
            if (code !in 200..299) throw SyncWireException("http-$code")
            val raw = readLimited(conn.inputStream, SyncEnvelope.MAX_FETCH_BYTES)
            return SyncNdjson.messages(raw)
        } catch (e: SyncWireException) {
            throw e
        } catch (e: Exception) {
            throw SyncWireException("net-" + e.javaClass.simpleName)
        } finally {
            conn?.disconnect()
        }
    }

    override fun publish(body: String): Boolean {
        val b = base()
        if (body.toByteArray(Charsets.UTF_8).size >= 4096) return false
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL("$b/$topic").openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                doOutput = true
                setRequestProperty("Content-Type", "text/plain; charset=utf-8")
            }
            conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            conn.responseCode in 200..299
        } catch (e: Exception) {
            false
        } finally {
            conn?.disconnect()
        }
    }

    private fun readLimited(input: InputStream, max: Int): String {
        val out = ByteArrayOutputStream()
        val buf = ByteArray(8192)
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            out.write(buf, 0, n)
            if (out.size() > max) throw SyncWireException("response-too-large")
        }
        return out.toString("UTF-8")
    }

    companion object {
        private const val CONNECT_TIMEOUT_MS = 8_000
        private const val READ_TIMEOUT_MS = 12_000
    }
}

/**
 * 自动同步触发器：单一 SyncOps 后台线程 + 单飞；运行中收到的新请求只记一笔「再跑一轮」。
 * 不引入后台定时 / 前台服务 / 闹钟。
 */
object SyncAutoSync {
    private val scheduled = AtomicBoolean(false)
    private val rerun = AtomicBoolean(false)

    fun request(context: Context) {
        val app = context.applicationContext
        if (!SyncPrefs.isEnabled(app)) return
        if (!scheduled.compareAndSet(false, true)) {
            rerun.set(true)
            return
        }
        SyncOps.run {
            try {
                do {
                    rerun.set(false)
                    try {
                        SyncEngine(app).syncNow()
                    } catch (t: Throwable) {
                        Log.w("SyncAutoSync", "sync failed: " + t.javaClass.simpleName)
                    }
                } while (rerun.get())
            } finally {
                scheduled.set(false)
            }
            // 关门口那一瞬进来的请求不能丢
            if (rerun.getAndSet(false)) request(app)
        }
    }
}

/** 给 UI 看的联网错误码 → 人话（不含主题/正文/钥匙）。 */
object SyncNetErrors {
    fun describe(code: String?): String {
        val c = code.orEmpty()
        if (c.isEmpty()) return ""
        return when {
            c == "not-enabled" -> "同步还没开启"
            c == "too-large-network" -> "同步包太大（联网上限 64KB），请用离线同步包"
            c == "publish-failed" -> "发布到 ntfy 失败：网络不通或被服务器拒绝"
            c.startsWith("http-") -> "ntfy 返回 HTTP ${c.removePrefix("http-")}"
            c.startsWith("net-") -> "网络不通（${c.removePrefix("net-")}）"
            c == "bad-server" -> "服务器地址不对（公网必须 https）"
            c == "bad-topic" -> "同步专用主题不可用"
            c == "response-too-large" -> "ntfy 缓存响应太大，已放弃这次拉取"
            c == "chunk-too-large" -> "分片过大（内部错误）"
            c == "sync-stale" -> "同步时本机状态又变了，下一轮会重试"
            else -> "联网同步失败（$c）"
        }
    }
}
