package com.bellnote.sync

import android.content.Context
import android.content.SharedPreferences

/**
 * 同步的本地配置（独立 SharedPreferences 文件，应用私有目录）。
 * 停用同步 = 清空这个文件 + 删除 sync_versions 表；账本表 todos 与系统日历一概不动。
 *
 * 主钥匙只存在这里（本机），不进日志、不进诊断包、不进回执。
 */
object SyncPrefs {
    private const val FILE = "bellnote_sync"
    private const val KEY_ENABLED = "enabled"
    private const val KEY_SERVER = "server"
    private const val KEY_SPACE = "space_id"
    private const val KEY_TOPIC = "sync_topic"
    private const val KEY_KEY = "key_b64"
    private const val KEY_DEVICE = "device_id"
    private const val KEY_NEXT_SEQ = "next_seq"
    private const val KEY_LAST_RESULT = "last_result"
    private const val KEY_LAST_RESULT_AT = "last_result_at"

    private fun sp(context: Context): SharedPreferences =
        context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE)

    fun isEnabled(context: Context): Boolean = sp(context).getBoolean(KEY_ENABLED, false)

    /** 已开启且配置完整时返回空间；否则 null。 */
    fun space(context: Context): SyncSpace? {
        val s = sp(context)
        if (!s.getBoolean(KEY_ENABLED, false)) return null
        val server = s.getString(KEY_SERVER, "") ?: ""
        val spaceId = s.getString(KEY_SPACE, "") ?: ""
        val topic = s.getString(KEY_TOPIC, "") ?: ""
        val key = s.getString(KEY_KEY, "") ?: ""
        if (server.isEmpty() || spaceId.isEmpty() || topic.isEmpty() || key.isEmpty()) return null
        return try {
            SyncSpace(server, spaceId, topic, key)
        } catch (e: Exception) {
            null
        }
    }

    fun deviceId(context: Context): String = sp(context).getString(KEY_DEVICE, "") ?: ""

    /** 每生成一个版本取一个全新的、本设备单调递增的序号。用 commit 保证落盘后才返回。 */
    @Synchronized
    fun allocateSeq(context: Context): Long {
        val s = sp(context)
        val next = s.getLong(KEY_NEXT_SEQ, 0L) + 1L
        s.edit().putLong(KEY_NEXT_SEQ, next).commit()
        return next
    }

    /** 新建 / 加入后覆盖整套配置（旧空间的东西全部清掉）。 */
    fun saveNewSpace(context: Context, space: SyncSpace, deviceId: String) {
        sp(context).edit().clear()
            .putBoolean(KEY_ENABLED, true)
            .putString(KEY_SERVER, space.server)
            .putString(KEY_SPACE, space.spaceId)
            .putString(KEY_TOPIC, space.topic)
            .putString(KEY_KEY, space.keyBase64)
            .putString(KEY_DEVICE, deviceId)
            .putLong(KEY_NEXT_SEQ, 0L)
            .apply()
    }

    fun clear(context: Context) {
        sp(context).edit().clear().apply()
    }

    fun lastResult(context: Context): String = sp(context).getString(KEY_LAST_RESULT, "") ?: ""
    fun lastResultAt(context: Context): Long = sp(context).getLong(KEY_LAST_RESULT_AT, 0L)

    fun setLastResult(context: Context, text: String) {
        sp(context).edit()
            .putString(KEY_LAST_RESULT, text)
            .putLong(KEY_LAST_RESULT_AT, System.currentTimeMillis())
            .apply()
    }
}
