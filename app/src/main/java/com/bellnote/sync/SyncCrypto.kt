package com.bellnote.sync

import java.io.ByteArrayOutputStream
import java.security.GeneralSecurityException
import java.security.SecureRandom
import java.util.zip.DataFormatException
import java.util.zip.Deflater
import java.util.zip.Inflater
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * 离线同步包的认证加密（纯 JVM，不依赖 android.*）。
 *
 * 文件布局（大端）：
 *   [0..7]   魔数 "BNSYNC01"
 *   [8]      格式版本 = 1
 *   [9]      标志位 = 0
 *   [10..21] 随机 nonce（12 字节）
 *   [22..25] 密文长度（含 16 字节 GCM tag）
 *   [26..]   AES-256-GCM 密文（明文 = 原始 deflate 压缩后的快照）
 *
 * 头部 26 字节整体作为 GCM 的 AAD —— 改头、改 nonce、改长度都会认证失败。
 * 加密钥匙 = HKDF-SHA256(配对码里的 256 位主钥匙, salt, info="bnsync/v1/file-key")，
 * 与主钥匙本身分离用途。
 */
object SyncCrypto {
    private val MAGIC = "BNSYNC01".toByteArray(Charsets.US_ASCII)
    const val FORMAT_VERSION = 1
    const val KEY_BYTES = 32
    const val NONCE_BYTES = 12
    const val TAG_BYTES = 16
    private const val FLAGS = 0
    private const val HEADER_BYTES = SyncLimits.HEADER_BYTES
    private val SALT = "bellnote-sync-v1".toByteArray(Charsets.US_ASCII)
    private const val INFO_FILE_KEY = "bnsync/v1/file-key"

    fun deriveFileKey(master: ByteArray): ByteArray {
        if (master.size != KEY_BYTES) throw SyncFormatException("bad-key")
        return Hkdf.derive(master, SALT, INFO_FILE_KEY.toByteArray(Charsets.US_ASCII), KEY_BYTES)
    }

    /** 加密一份快照：先压缩、再认证加密；每次随机 nonce，同一份明文两次密文不同。 */
    fun encrypt(snapshot: ByteArray, masterKey: ByteArray, random: SecureRandom = SecureRandom()): ByteArray {
        if (masterKey.size != KEY_BYTES) throw SyncFormatException("bad-key")
        if (snapshot.isEmpty()) throw SyncFormatException("empty-snapshot")
        if (snapshot.size > SyncLimits.MAX_SNAPSHOT_BYTES) throw SyncFormatException("too-large")
        val compressed = deflate(snapshot)
        if (compressed.size > SyncLimits.MAX_COMPRESSED_BYTES) throw SyncFormatException("too-large")
        val nonce = ByteArray(NONCE_BYTES)
        random.nextBytes(nonce)
        return seal(compressed, deriveFileKey(masterKey), nonce)
    }

    /** 解密一个同步包；任何失败都抛 SyncFormatException，绝不返回半截数据。 */
    fun decrypt(packageBytes: ByteArray, masterKey: ByteArray): ByteArray {
        if (masterKey.size != KEY_BYTES) throw SyncFormatException("bad-key")
        val snapshot = decryptRaw(packageBytes, masterKey)
        if (snapshot.size > SyncLimits.MAX_SNAPSHOT_BYTES) throw SyncFormatException("too-large")
        return snapshot
    }

    internal fun seal(compressed: ByteArray, fileKey: ByteArray, nonce: ByteArray): ByteArray {
        if (compressed.size > SyncLimits.MAX_COMPRESSED_BYTES) throw SyncFormatException("too-large")
        if (nonce.size != NONCE_BYTES) throw SyncFormatException("bad-nonce")
        if (fileKey.size != KEY_BYTES) throw SyncFormatException("bad-key")
        val cipherLen = compressed.size + TAG_BYTES
        val header = ByteArray(HEADER_BYTES)
        System.arraycopy(MAGIC, 0, header, 0, MAGIC.size)
        header[8] = FORMAT_VERSION.toByte()
        header[9] = FLAGS.toByte()
        System.arraycopy(nonce, 0, header, 10, NONCE_BYTES)
        putInt(header, 22, cipherLen)
        if (header.size + cipherLen > SyncLimits.MAX_PACKAGE_BYTES) throw SyncFormatException("too-large")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(fileKey, "AES"), GCMParameterSpec(128, nonce))
        cipher.updateAAD(header)
        val ciphertext = cipher.doFinal(compressed)
        val out = ByteArray(header.size + ciphertext.size)
        System.arraycopy(header, 0, out, 0, header.size)
        System.arraycopy(ciphertext, 0, out, header.size, ciphertext.size)
        return out
    }

    private fun decryptRaw(packageBytes: ByteArray, masterKey: ByteArray): ByteArray {
        if (packageBytes.size < HEADER_BYTES) throw SyncFormatException("truncated")
        if (packageBytes.size > SyncLimits.MAX_PACKAGE_BYTES) throw SyncFormatException("too-large")
        for (i in MAGIC.indices) {
            if (packageBytes[i] != MAGIC[i]) throw SyncFormatException("bad-magic")
        }
        if ((packageBytes[8].toInt() and 0xFF) != FORMAT_VERSION) throw SyncFormatException("bad-version")
        if ((packageBytes[9].toInt() and 0xFF) != FLAGS) throw SyncFormatException("bad-header")
        val header = packageBytes.copyOfRange(0, HEADER_BYTES)
        val nonce = packageBytes.copyOfRange(10, 10 + NONCE_BYTES)
        val cipherLen = getInt(packageBytes, 22)
        if (cipherLen < TAG_BYTES) throw SyncFormatException("bad-length")
        if (header.size + cipherLen != packageBytes.size) throw SyncFormatException("truncated")
        if (cipherLen - TAG_BYTES > SyncLimits.MAX_COMPRESSED_BYTES) throw SyncFormatException("too-large")
        val ciphertext = packageBytes.copyOfRange(HEADER_BYTES, packageBytes.size)
        val plain: ByteArray = try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE,
                SecretKeySpec(deriveFileKey(masterKey), "AES"),
                GCMParameterSpec(128, nonce)
            )
            cipher.updateAAD(header)
            cipher.doFinal(ciphertext)
        } catch (e: AEADBadTagException) {
            throw SyncFormatException("bad-key-or-tampered")
        } catch (e: GeneralSecurityException) {
            throw SyncFormatException("decrypt-failed")
        }
        return inflate(plain)
    }

    internal fun deflate(raw: ByteArray): ByteArray {
        val deflater = Deflater(Deflater.BEST_COMPRESSION, true)
        try {
            deflater.setInput(raw)
            deflater.finish()
            val out = ByteArrayOutputStream()
            val buf = ByteArray(8192)
            while (!deflater.finished()) {
                val n = deflater.deflate(buf)
                if (n == 0 && deflater.needsInput()) throw SyncFormatException("compress-failed")
                out.write(buf, 0, n)
                if (out.size() > SyncLimits.MAX_COMPRESSED_BYTES) throw SyncFormatException("too-large")
            }
            return out.toByteArray()
        } finally {
            deflater.end()
        }
    }

    internal fun inflate(compressed: ByteArray): ByteArray {
        val inflater = Inflater(true)
        try {
            inflater.setInput(compressed)
            val out = ByteArrayOutputStream()
            val buf = ByteArray(8192)
            while (!inflater.finished()) {
                val n = try {
                    inflater.inflate(buf)
                } catch (e: DataFormatException) {
                    throw SyncFormatException("corrupt-compressed")
                }
                if (n == 0) {
                    if (inflater.needsInput() || inflater.needsDictionary()) {
                        throw SyncFormatException("corrupt-compressed")
                    }
                }
                out.write(buf, 0, n)
                if (out.size() > SyncLimits.MAX_SNAPSHOT_BYTES) throw SyncFormatException("too-large")
            }
            if (inflater.remaining > 0) throw SyncFormatException("trailing-bytes")
            return out.toByteArray()
        } finally {
            inflater.end()
        }
    }

    private fun putInt(buf: ByteArray, at: Int, v: Int) {
        buf[at] = (v ushr 24).toByte()
        buf[at + 1] = (v ushr 16).toByte()
        buf[at + 2] = (v ushr 8).toByte()
        buf[at + 3] = v.toByte()
    }

    private fun getInt(buf: ByteArray, at: Int): Int =
        ((buf[at].toInt() and 0xFF) shl 24) or
            ((buf[at + 1].toInt() and 0xFF) shl 16) or
            ((buf[at + 2].toInt() and 0xFF) shl 8) or
            (buf[at + 3].toInt() and 0xFF)
}

/** HKDF-SHA256 (RFC 5869)。只用来从主钥匙派生同步包加密钥匙。 */
object Hkdf {
    private const val HASH_BYTES = 32

    fun derive(ikm: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
        require(length in 1..(255 * HASH_BYTES)) { "bad HKDF length" }
        val mac = Mac.getInstance("HmacSHA256")
        val actualSalt = if (salt.isEmpty()) ByteArray(HASH_BYTES) else salt
        mac.init(SecretKeySpec(actualSalt, "HmacSHA256"))
        val prk = mac.doFinal(ikm)
        mac.init(SecretKeySpec(prk, "HmacSHA256"))
        val out = ByteArrayOutputStream()
        var prev = ByteArray(0)
        var counter = 1
        while (out.size() < length) {
            mac.update(prev)
            mac.update(info)
            mac.update(counter.toByte())
            prev = mac.doFinal()
            out.write(prev)
            counter++
        }
        return out.toByteArray().copyOf(length)
    }
}
