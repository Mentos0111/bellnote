package com.bellnote.sync

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.util.Log
import com.bellnote.data.TodoStore

/**
 * 本地写账钩子：TodoStore 每次本地新增/修改/删除（含对账删除、基线导入）在同一个 SQLite 事务里
 * 调到它。同步关闭时直接返回，不读写版本表、不产生额外开销。
 *
 * 返回值只区分「写了新版本（true）」与「内容没变，无需写（false）」；写入失败 / 冲突未选
 * 一律抛 [SyncWriteRejectedException]，由 TodoStore 回滚账本事务并抛给调用处（H3 / M5）。
 *
 * 同一个内容重复写不产生新版本（避免 ntfy 重发 / 重复点保存制造假的并发）。
 * 远端落库走 TodoStore.applyRemote*，不经过这个钩子 → 不会产生回声版本。
 */
object SyncLocalHook {
    private const val TAG = "SyncLocalHook"

    fun onUpsert(context: Context, db: SQLiteDatabase, todoId: String, content: TodoContent): Boolean =
        writeVersion(context, db, todoId, content.normalized())

    /**
     * 删除：墓碑保留被删那一条的标题 / 开始时间等原字段（M6）——
     * 首次加入空间遇到同一条的旧版本时才能按「标题 + 开始时间」exact 口径认成同一条、不复活。
     */
    fun onDelete(context: Context, db: SQLiteDatabase, todoId: String, oldContent: TodoContent): Boolean {
        val tomb = oldContent.copy(present = false).normalized()
        return writeVersion(context, db, todoId, tomb)
    }

    private fun writeVersion(
        context: Context,
        db: SQLiteDatabase,
        todoId: String,
        content: TodoContent
    ): Boolean {
        if (todoId.isBlank()) return false
        if (!SyncPrefs.isEnabled(context)) return false
        val deviceId = SyncPrefs.deviceId(context)
        if (!SyncIds.isHexId(deviceId)) throw SyncWriteRejectedException("sync-not-ready")

        val versions = try {
            SyncDb.loadForTodo(db, todoId)
        } catch (e: Exception) {
            throw SyncWriteRejectedException("version-read-failed")
        }
        val ledger = SyncLedger(versions)
        when (LocalWritePolicy.decide(ledger, todoId, content)) {
            LocalWritePolicy.Decision.UNCHANGED -> return false
            LocalWritePolicy.Decision.CONFLICT_BLOCKED -> throw SyncWriteRejectedException("conflict-pending")
            LocalWritePolicy.Decision.WRITE -> Unit
        }
        if (SyncValidate.content(content) != null) throw SyncWriteRejectedException("invalid-content")

        val maxOwn = maxOf(
            SyncDb.maxDeviceSeq(db, deviceId),
            versions.maxOfOrNull { it.vector[deviceId] ?: 0L } ?: 0L
        )
        var seq = SyncPrefs.allocateSeq(context)
        while (seq <= maxOwn) seq = SyncPrefs.allocateSeq(context)
        val vector = VersionMath.extendVector(versions, deviceId, seq)
        val version = SyncVersion(todoId, deviceId, seq, vector, content)
        SyncValidate.version(version)?.let { throw SyncWriteRejectedException("invalid-content") }
        try {
            SyncDb.insert(db, version)
        } catch (e: Exception) {
            // 只记异常类型，不打印待办内容 / 向量 / 钥匙
            Log.w(TAG, "写同步版本失败：${e.javaClass.simpleName}")
            throw SyncWriteRejectedException("version-write-failed")
        }
        return true
    }
}

/** 给界面 / 收件 / 对账做「这条是不是冲突未选」的前置检查（不做任何写入）。 */
object SyncConflictQuery {
    fun isConflicting(store: TodoStore, localId: Long): Boolean {
        val syncId = store.syncIdOf(localId) ?: return false
        return isConflictingSyncId(store.syncWritableDatabase(), syncId)
    }

    fun isConflictingSyncId(db: SQLiteDatabase, syncId: String): Boolean {
        return try {
            val versions = SyncDb.loadForTodo(db, syncId)
            if (versions.isEmpty()) false else SyncLedger(versions).outcome(syncId).conflict
        } catch (e: Exception) {
            false
        }
    }

    fun isConflictingEvent(context: Context, eventId: Long): Boolean {
        if (eventId <= 0) return false
        return try {
            TodoStore(context).syncConflictForEvent(eventId)
        } catch (e: Exception) {
            false
        }
    }
}
