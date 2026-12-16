package com.bellnote.sync

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import com.bellnote.data.TodoStore

/**
 * sync_versions 表的读写（与 todos 在同一个 SQLite 库里，共用 TodoStore 的连接与事务）。
 * 这个表是「同步暂存表」：停用同步时清空它，账本 todos 和日历不受影响。
 */
internal object SyncDb {
    private const val TABLE = SyncSchema.TABLE

    fun loadAll(db: SQLiteDatabase): List<SyncVersion> {
        val out = ArrayList<SyncVersion>()
        db.rawQuery("SELECT * FROM $TABLE", null).use { c -> readAll(c, out) }
        out.sortWith(compareBy({ it.todoId }, { it.deviceId }, { it.seq }))
        return out
    }

    fun loadForTodo(db: SQLiteDatabase, todoId: String): List<SyncVersion> {
        val out = ArrayList<SyncVersion>()
        db.rawQuery("SELECT * FROM $TABLE WHERE ${SyncSchema.COL_TODO_ID} = ?", arrayOf(todoId)).use { c ->
            readAll(c, out)
        }
        out.sortWith(compareBy({ it.deviceId }, { it.seq }))
        return out
    }

    private fun readAll(c: android.database.Cursor, out: MutableList<SyncVersion>) {
        while (c.moveToNext()) {
            try {
                val vector = VectorCodec.decode(c.getString(c.getColumnIndexOrThrow(SyncSchema.COL_VECTOR)))
                val content = TodoContent(
                    title = c.getString(c.getColumnIndexOrThrow(SyncSchema.COL_TITLE)) ?: "",
                    startMillis = c.getLong(c.getColumnIndexOrThrow(SyncSchema.COL_START)),
                    durationMinutes = c.getInt(c.getColumnIndexOrThrow(SyncSchema.COL_DURATION)),
                    note = if (c.isNull(c.getColumnIndexOrThrow(SyncSchema.COL_NOTE))) null
                    else c.getString(c.getColumnIndexOrThrow(SyncSchema.COL_NOTE)),
                    repeat = c.getString(c.getColumnIndexOrThrow(SyncSchema.COL_REPEAT)) ?: "NONE",
                    present = c.getInt(c.getColumnIndexOrThrow(SyncSchema.COL_PRESENT)) == 1
                )
                out.add(
                    SyncVersion(
                        todoId = c.getString(c.getColumnIndexOrThrow(SyncSchema.COL_TODO_ID)),
                        deviceId = c.getString(c.getColumnIndexOrThrow(SyncSchema.COL_DEVICE_ID)),
                        seq = c.getLong(c.getColumnIndexOrThrow(SyncSchema.COL_SEQ)),
                        vector = vector,
                        content = content
                    )
                )
            } catch (e: Exception) {
                // 单行坏了不阻止读其它行（不打印内容）
            }
        }
    }

    fun insert(db: SQLiteDatabase, v: SyncVersion) {
        val values = ContentValues().apply {
            put(SyncSchema.COL_TODO_ID, v.todoId)
            put(SyncSchema.COL_DEVICE_ID, v.deviceId)
            put(SyncSchema.COL_SEQ, v.seq)
            put(SyncSchema.COL_VECTOR, VectorCodec.encode(v.vector))
            put(SyncSchema.COL_PRESENT, if (v.content.present) 1 else 0)
            put(SyncSchema.COL_TITLE, v.content.title)
            put(SyncSchema.COL_START, v.content.startMillis)
            put(SyncSchema.COL_DURATION, v.content.durationMinutes)
            put(SyncSchema.COL_NOTE, v.content.note)
            put(SyncSchema.COL_REPEAT, v.content.repeat)
        }
        db.insertOrThrow(TABLE, null, values)
    }

    fun replaceAll(db: SQLiteDatabase, versions: List<SyncVersion>) {
        db.delete(TABLE, null, null)
        for (v in versions) insert(db, v)
    }

    fun count(db: SQLiteDatabase): Int =
        db.rawQuery("SELECT COUNT(*) FROM $TABLE", null).use { c -> if (c.moveToFirst()) c.getInt(0) else 0 }

    /** 本设备已经用过的最大序号（保证全局单调、不撞号）。 */
    fun maxDeviceSeq(db: SQLiteDatabase, deviceId: String): Long =
        db.rawQuery(
            "SELECT MAX(${SyncSchema.COL_SEQ}) FROM $TABLE WHERE ${SyncSchema.COL_DEVICE_ID} = ?",
            arrayOf(deviceId)
        ).use { c -> if (c.moveToFirst() && !c.isNull(0)) c.getLong(0) else 0L }

    fun clear(db: SQLiteDatabase) {
        db.delete(TABLE, null, null)
    }

    // ---- 日历待重试队列（H4 / M3） ----

    fun addPending(db: SQLiteDatabase, todoId: String) {
        val values = ContentValues().apply { put(SyncSchema.COL_PENDING_TODO_ID, todoId) }
        db.insertWithOnConflict(SyncSchema.TABLE_PENDING_CALENDAR, null, values, SQLiteDatabase.CONFLICT_IGNORE)
    }

    fun removePending(db: SQLiteDatabase, todoId: String) {
        db.delete(SyncSchema.TABLE_PENDING_CALENDAR, "${SyncSchema.COL_PENDING_TODO_ID} = ?", arrayOf(todoId))
    }

    fun pendingIds(db: SQLiteDatabase): List<String> {
        val out = ArrayList<String>()
        db.rawQuery("SELECT ${SyncSchema.COL_PENDING_TODO_ID} FROM ${SyncSchema.TABLE_PENDING_CALENDAR} ORDER BY 1", null)
            .use { c -> while (c.moveToNext()) out.add(c.getString(0)) }
        return out
    }

    fun clearPending(db: SQLiteDatabase) {
        db.delete(SyncSchema.TABLE_PENDING_CALENDAR, null, null)
    }

    // ---- 复活时清掉的旧日历事件号（排队删掉，防残留两份） ----

    fun addOrphan(db: SQLiteDatabase, eventId: Long) {
        if (eventId <= 0) return
        val values = ContentValues().apply { put(SyncSchema.COL_ORPHAN_EVENT_ID, eventId) }
        db.insertWithOnConflict(SyncSchema.TABLE_ORPHAN_EVENTS, null, values, SQLiteDatabase.CONFLICT_IGNORE)
    }

    fun removeOrphan(db: SQLiteDatabase, eventId: Long) {
        db.delete(SyncSchema.TABLE_ORPHAN_EVENTS, "${SyncSchema.COL_ORPHAN_EVENT_ID} = ?", arrayOf(eventId.toString()))
    }

    fun orphanIds(db: SQLiteDatabase): List<Long> {
        val out = ArrayList<Long>()
        db.rawQuery("SELECT ${SyncSchema.COL_ORPHAN_EVENT_ID} FROM ${SyncSchema.TABLE_ORPHAN_EVENTS} ORDER BY 1", null)
            .use { c -> while (c.moveToNext()) out.add(c.getLong(0)) }
        return out
    }

    fun clearOrphans(db: SQLiteDatabase) {
        db.delete(SyncSchema.TABLE_ORPHAN_EVENTS, null, null)
    }
}

/** Android 侧的版本持久化入口（使用 TodoStore 的库文件）。 */
class SyncRepository(context: Context) {
    private val store = TodoStore(context)

    fun database(): SQLiteDatabase = store.syncWritableDatabase()

    fun loadVersions(): List<SyncVersion> = SyncDb.loadAll(database())

    /** 用一份完整、已验证的版本集合原子替换暂存表。 */
    fun replaceVersions(versions: List<SyncVersion>) {
        val db = database()
        db.beginTransaction()
        try {
            SyncDb.replaceAll(db, versions)
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    fun versionCount(): Int = SyncDb.count(database())

    fun clearVersions() {
        val db = database()
        db.beginTransaction()
        try {
            SyncDb.clear(db)
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    /** 首次加入空间：把本机账本行的 sync_id 换成规范待办号（同时版本号也重映射）。 */
    fun relinkLedger(db: SQLiteDatabase, from: String, to: String) {
        if (from == to || from.isBlank()) return
        db.update(
            "todos",
            ContentValues().apply { put("sync_id", to) },
            "sync_id = ?",
            arrayOf(from)
        )
        // R2：待重试日历队列里的 todo_id 也要跟着改名（否则首认领后按旧 id 找不到，pending 被静默删掉）。
        // 目标 id 已经有 pending 时合并去重（保留目标那条，删掉旧名那条），不能丢。
        val pendingTable = SyncSchema.TABLE_PENDING_CALENDAR
        val col = SyncSchema.COL_PENDING_TODO_ID
        val targetExists = try {
            db.rawQuery("SELECT 1 FROM $pendingTable WHERE $col = ? LIMIT 1", arrayOf(to))
                .use { it.moveToFirst() }
        } catch (e: Exception) {
            false
        }
        try {
            if (targetExists) {
                db.delete(pendingTable, "$col = ?", arrayOf(from))
            } else {
                db.update(pendingTable, ContentValues().apply { put(col, to) }, "$col = ?", arrayOf(from))
            }
        } catch (e: Exception) {
            android.util.Log.w("SyncStore", "rekey pending 失败：${e.javaClass.simpleName}")
        }
    }

    fun pendingIds(): List<String> = SyncDb.pendingIds(database())
    fun orphanIds(): List<Long> = SyncDb.orphanIds(database())
}
