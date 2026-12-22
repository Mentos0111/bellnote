package com.bellnote.sync

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.security.SecureRandom
import java.util.Base64
import java.util.zip.CRC32

/**
 * 加密 / 配对码：错钥匙、改头、改密文、截断、超限、未知版本都必须报错。
 */
class SyncCryptoTest {

    private val devA = "a".repeat(32)
    private val todo1 = "1".repeat(32)
    private val start = 1_800_000_000_000L

    private fun key(seed: Int): ByteArray = ByteArray(32) { (seed + it * 7).toByte() }

    private fun sampleVersions(): List<SyncVersion> {
        val ledger = SyncLedger()
        ledger.localVersion(
            todo1,
            TodoContent("SECRET-TITLE-XYZ", start, 30, "SECRET-NOTE-XYZ", "DAILY", true),
            devA, 1L
        )
        ledger.localVersion(todo1, TodoContent.TOMBSTONE, devA, 2L)
        return ledger.all()
    }

    private fun sampleSnapshot(): ByteArray = SyncSnapshot.encode(sampleVersions())

    private fun expectCode(expected: String, block: () -> Unit) {
        val ex = try {
            block()
            null
        } catch (e: SyncFormatException) {
            e
        }
        assertEquals("expected SyncFormatException($expected)", expected, ex?.code)
    }

    // ---------------- HKDF ----------------

    @Test
    fun hkdfMatchesRfc5869TestCaseOne() {
        val ikm = ByteArray(22) { 0x0b }
        val salt = ByteArray(13) { it.toByte() }
        val info = ByteArray(10) { (0xf0 + it).toByte() }
        val okm = Hkdf.derive(ikm, salt, info, 42)
        val expected = "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"
        assertEquals(expected, SyncIds.hex(okm))
    }

    @Test
    fun fileKeyIsDerivedNotTheMasterKey() {
        val master = key(5)
        val fileKey = SyncCrypto.deriveFileKey(master)
        assertEquals(32, fileKey.size)
        assertFalse(fileKey.contentEquals(master))
        assertArrayEquals(fileKey, SyncCrypto.deriveFileKey(master))
        assertFalse(fileKey.contentEquals(SyncCrypto.deriveFileKey(key(6))))
    }

    // ---------------- AES-256-GCM ----------------

    @Test
    fun samePlaintextEncryptsDifferentlyEachTimeAndRoundTrips() {
        val snapshot = sampleSnapshot()
        val master = key(1)
        val c1 = SyncCrypto.encrypt(snapshot, master)
        val c2 = SyncCrypto.encrypt(snapshot, master)
        assertFalse(c1.contentEquals(c2))
        assertEquals("BNSYNC01", String(c1.copyOfRange(0, 8), Charsets.US_ASCII))
        assertEquals(1, c1[8].toInt())
        assertArrayEquals(snapshot, SyncCrypto.decrypt(c1, master))
        assertArrayEquals(snapshot, SyncCrypto.decrypt(c2, master))
    }

    @Test
    fun packageContainsNoPlaintextTitleOrNote() {
        val pkg = SyncCrypto.encrypt(sampleSnapshot(), key(1))
        val raw = String(pkg, Charsets.ISO_8859_1)
        assertFalse(raw.contains("SECRET-TITLE-XYZ"))
        assertFalse(raw.contains("SECRET-NOTE-XYZ"))
    }

    @Test
    fun wrongKeyIsRejected() {
        val pkg = SyncCrypto.encrypt(sampleSnapshot(), key(1))
        expectCode("bad-key-or-tampered") { SyncCrypto.decrypt(pkg, key(2)) }
        expectCode("bad-key") { SyncCrypto.decrypt(pkg, ByteArray(31)) }
        expectCode("bad-key") { SyncCrypto.encrypt(sampleSnapshot(), ByteArray(31)) }
    }

    @Test
    fun tamperedHeaderIsRejected() {
        val pkg = SyncCrypto.encrypt(sampleSnapshot(), key(1))
        val m = key(1)

        fun mutated(index: Int, value: Int): ByteArray = pkg.copyOf().also { it[index] = value.toByte() }

        expectCode("bad-magic") { SyncCrypto.decrypt(mutated(0, 'X'.code), m) }
        expectCode("bad-version") { SyncCrypto.decrypt(mutated(8, 2), m) }
        expectCode("bad-header") { SyncCrypto.decrypt(mutated(9, 1), m) }
        expectCode("bad-key-or-tampered") { SyncCrypto.decrypt(pkg.copyOf().also { it[12] = (it[12].toInt() xor 1).toByte() }, m) }
        expectCode("truncated") { SyncCrypto.decrypt(pkg.copyOf().also { it[25] = (it[25].toInt() xor 1).toByte() }, m) }
    }

    @Test
    fun tamperedCiphertextTruncatedAndTrailingBytesAreRejected() {
        val pkg = SyncCrypto.encrypt(sampleSnapshot(), key(1))
        val m = key(1)
        expectCode("bad-key-or-tampered") {
            SyncCrypto.decrypt(pkg.copyOf().also { it[it.size - 1] = (it[it.size - 1].toInt() xor 1).toByte() }, m)
        }
        expectCode("truncated") { SyncCrypto.decrypt(pkg.copyOf(pkg.size - 1), m) }
        expectCode("truncated") { SyncCrypto.decrypt(pkg.copyOf(10), m) }
        expectCode("truncated") { SyncCrypto.decrypt(pkg + byteArrayOf(0), m) }
    }

    @Test
    fun oversizeSnapshotAndPackageAreRejectedBeforeDoingWork() {
        val m = key(1)
        expectCode("too-large") { SyncCrypto.encrypt(ByteArray(SyncLimits.MAX_SNAPSHOT_BYTES + 1), m) }
        expectCode("too-large") { SyncCrypto.decrypt(ByteArray(SyncLimits.MAX_PACKAGE_BYTES + 1), m) }
        expectCode("empty-snapshot") { SyncCrypto.encrypt(ByteArray(0), m) }
    }

    @Test
    fun oversizeDecompressedPayloadIsRejectedAfterDecrypt() {
        // 合法密文里塞进一个超过解压上限的 deflate 流（全是 0，压缩率极高）
        val raw = ByteArray(SyncLimits.MAX_SNAPSHOT_BYTES + 1)
        val compressed = SyncCrypto.deflate(raw)
        assertTrue(compressed.size < SyncLimits.MAX_COMPRESSED_BYTES)
        val nonce = ByteArray(SyncCrypto.NONCE_BYTES).also { SecureRandom().nextBytes(it) }
        val sealed = SyncCrypto.seal(compressed, SyncCrypto.deriveFileKey(key(1)), nonce)
        expectCode("too-large") { SyncCrypto.decrypt(sealed, key(1)) }
    }

    // ---------------- 配对码 ----------------

    @Test
    fun pairCodeRoundTripsAllFieldsIncludingPrivateHttp() {
        val space = PairCode.newSpace("http://192.168.1.20:8088")
        assertEquals("http://192.168.1.20:8088", space.server)
        val code = PairCode.encode(space)
        assertTrue(code.startsWith(PairCode.PREFIX))
        val back = PairCode.decode(code)
        assertEquals(space.server, back.server)
        assertEquals(space.spaceId, back.spaceId)
        assertEquals(space.topic, back.topic)
        assertEquals(space.keyBase64, back.keyBase64)
        assertEquals(32, back.keyBytes().size)
        // 多点空白/换行也能粘
        assertEquals(back, PairCode.decode("  " + code + "\n"))
    }

    @Test
    fun newSpaceUsesIndependentRandomKeysIdsAndDedicatedTopic() {
        val existingReceiveTopic = "todo-f5300772084c8294"
        val s1 = PairCode.newSpace("https://ntfy.sh", setOf(existingReceiveTopic))
        val s2 = PairCode.newSpace("https://ntfy.sh", setOf(existingReceiveTopic))
        assertEquals(32, s1.keyBytes().size)
        assertTrue(SyncIds.isHexId(s1.spaceId))
        assertTrue(s1.topic.startsWith("bellnote-sync-"))
        assertNotEquals(existingReceiveTopic, s1.topic)
        assertNotEquals(existingReceiveTopic, s2.topic)
        assertNotEquals(s1.topic, s2.topic)
        assertNotEquals(s1.spaceId, s2.spaceId)
        assertNotEquals(s1.keyBase64, s2.keyBase64)
        // 主题不是从钥匙截出来的：都不含钥匙十六进制串
        assertFalse(s1.topic.contains(SyncIds.hex(s1.keyBytes())))
        assertFalse(s1.spaceId.contains(SyncIds.hex(s1.keyBytes())))
    }

    @Test
    fun pairCodeIsTheKeyButDoesNotLeakPlaintextTitleNoteOrHexKey() {
        val space = PairCode.newSpace("https://ntfy.sh")
        val code = PairCode.encode(space)
        val hexKey = SyncIds.hex(space.keyBytes())
        assertFalse(code.contains(hexKey))
        // 配对码里本来就不带待办；再确认没有明文标题/备注
        assertFalse(code.contains("SECRET-TITLE-XYZ"))
        assertFalse(code.contains("SECRET-NOTE-XYZ"))
        // 但解出来的确实是那 32 字节钥匙
        assertArrayEquals(space.keyBytes(), PairCode.decode(code).keyBytes())
    }

    @Test
    fun publicPlainHttpServerIsRejected() {
        expectCode("bad-server") { PairCode.newSpace("http://example.com") }
        expectCode("bad-server") {
            PairCode.encode(SyncSpace("http://example.com", "a".repeat(32), "bellnote-sync-abc", "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"))
        }
    }

    @Test
    fun pairCodeTyposTruncationAndUnknownVersionAreRejected() {
        val code = PairCode.encode(PairCode.newSpace("https://ntfy.sh"))
        expectCode("bad-pair-code") { PairCode.decode("BNSYNC1.") }
        expectCode("bad-pair-code") { PairCode.decode("hello") }
        expectCode("bad-pair-code") { PairCode.decode(code.dropLast(4)) }
        // 改 payload 中间一个字节（保持 Base64 合法）：CRC 必须不对而拒绝。
        // 不能只改末尾字符：Base64 末尾几位的未用位可能解出同一串字节（v3 变长后就会撞上）。
        val typo = rewritePairCode(code) { it[it.size / 2] = (it[it.size / 2].toInt() xor 1).toByte() }
        val ex = try {
            PairCode.decode(typo)
            null
        } catch (e: SyncFormatException) {
            e
        }
        assertTrue(ex != null)

        // 2 现在是带范围的合法格式；未知版本用 9
        val withUnknownVersion = rewritePairCode(code) { it[4] = 9 }
        expectCode("bad-version") { PairCode.decode(withUnknownVersion) }
    }

    private fun rewritePairCode(code: String, mutate: (ByteArray) -> Unit): String {
        val encoded = code.removePrefix(PairCode.PREFIX)
        val pad = (4 - encoded.length % 4) % 4
        val bytes = Base64.getUrlDecoder().decode(encoded + "=".repeat(pad))
        val payload = bytes.copyOfRange(0, bytes.size - 4)
        mutate(payload)
        val crc = CRC32().apply { update(payload) }.value
        val out = ByteArray(payload.size + 4)
        System.arraycopy(payload, 0, out, 0, payload.size)
        out[payload.size] = (crc ushr 24).toByte()
        out[payload.size + 1] = (crc ushr 16).toByte()
        out[payload.size + 2] = (crc ushr 8).toByte()
        out[payload.size + 3] = crc.toByte()
        return PairCode.PREFIX + Base64.getUrlEncoder().withoutPadding().encodeToString(out)
    }
}
