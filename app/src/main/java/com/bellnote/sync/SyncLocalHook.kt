package com.bellnote.sync

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.util.Log

/**
 * 本地写账钩子：TodoStore 每次本地新增/修改/删除（含对账删除、基线导入）在同一个 SQLite 事务里
 * 调到它。同步关闭时直接返回，不读写版本表、不产生额外开销。
 *
 * 这里只生成「整条版本」：向量 = 当前全部已知版本的并集 + 本设备新序号。
 * 同一内容重复写不产生新版本（避免 ntfy 重发 / 重复点保存制造假的并发）。
 * 远端落库走 TodoStore.applyRemote*，不经过这个钩子 → 不会产生回声版本。
 */
object SyncLocalHook {
    private const val TAG = "SyncLocalHook"

    fun onUpsert(context: Context, db: SQLiteDatabase, todoId: String, content: TodoContent): Boolean =
        writeVersion(context, db, todoId, content.normalized(), isDelete = false)

    fun onDelete(context: Context, db: SQLiteDatabase, todoId: String): Boolean =
        writeVersion(context, db, todoId, TodoContent.TOMBSTONE, isDelete = true)

    private fun writeVersion(
        context: Context,
        db: SQLiteDatabase,
        todoId: String,
        content: TodoContent,
        isDelete: Boolean
    ): Boolean {
        try {
            if (todoId.isBlank()) return false
            if (!SyncPrefs.isEnabled(context)) return false
            val deviceId = SyncPrefs.deviceId(context)
            if (!SyncIds.isHexId(deviceId)) return false

            val versions = SyncDb.loadForTodo(db, todoId)
            val ledger = SyncLedger(versions)
            val outcome = ledger.outcome(todoId)
            if (!outcome.conflict && outcome.heads.isNotEmpty()) {
                val heads = outcome.heads.map { it.content.normalized() }.distinct()
                if (heads.size == 1 && heads[0] == content) return false
            }
            if (isDelete && versions.isEmpty()) return false

            val maxOwn = maxOf(
                SyncDb.maxDeviceSeq(db, deviceId),
                versions.maxOfOrNull { it.vector[deviceId] ?: 0L } ?: 0L
            )
            var seq = SyncPrefs.allocateSeq(context)
            while (seq <= maxOwn) seq = SyncPrefs.allocateSeq(context)
            val vector = VersionMath.extendVector(versions, deviceId, seq)
            val version = SyncVersion(todoId, deviceId, seq, vector, content)
            SyncValidate.version(version)?.let { return false }
            SyncDb.insert(db, version)
            return true
        } catch (e: Exception) {
            // 只记异常类型，不打印待办内容 / 向量 / 钥匙
            Log.w(TAG, "写同步版本失败：${e.javaClass.simpleName}")
            return false
        }
    }
}
