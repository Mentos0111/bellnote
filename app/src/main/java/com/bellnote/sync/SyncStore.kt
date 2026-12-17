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
                // 扩展列：老库刚加列时行里是默认值；按列名安全读取（列不存在 → 默认 Bellnote）
                fun optStr(col: String): String? {
                    val i = c.getColumnIndex(col)
                    return if (i >= 0 && !c.isNull(i)) c.getString(i) else null
                }
                fun optInt(col: String, def: Int = 0): Int {
                    val i = c.getColumnIndex(col)
                    return if (i >= 0 && !c.isNull(i)) c.getInt(i) else def
                }
                val content = TodoContent(
                    title = c.getString(c.getColumnIndexOrThrow(SyncSchema.COL_TITLE)) ?: "",
                    startMillis = c.getLong(c.getColumnIndexOrThrow(SyncSchema.COL_START)),
                    durationMinutes = c.getInt(c.getColumnIndexOrThrow(SyncSchema.COL_DURATION)),
                    note = if (c.isNull(c.getColumnIndexOrThrow(SyncSchema.COL_NOTE))) null
                    else c.getString(c.getColumnIndexOrThrow(SyncSchema.COL_NOTE)),
                    repeat = c.getString(c.getColumnIndexOrThrow(SyncSchema.COL_REPEAT)) ?: "NONE",
                    present = c.getInt(c.getColumnIndexOrThrow(SyncSchema.COL_PRESENT)) == 1,
                    kind = optStr(SyncSchema.COL_KIND) ?: TodoContent.KIND_BELLNOTE,
                    allDay = optInt(SyncSchema.COL_ALL_DAY) == 1,
                    location = optStr(SyncSchema.COL_LOCATION),
                    rrule = optStr(SyncSchema.COL_RRULE),
                    durationRaw = optStr(SyncSchema.COL_DURATION_RAW),
                    readOnly = optInt(SyncSchema.COL_READ_ONLY) == 1,
                    ownerDevice = optStr(SyncSchema.COL_OWNER_DEVICE) ?: ""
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
        val c = v.content
        val values = ContentValues().apply {
            put(SyncSchema.COL_TODO_ID, v.todoId)
            put(SyncSchema.COL_DEVICE_ID, v.deviceId)
            put(SyncSchema.COL_SEQ, v.seq)
            put(SyncSchema.COL_VECTOR, VectorCodec.encode(v.vector))
            put(SyncSchema.COL_PRESENT, if (c.present) 1 else 0)
            put(SyncSchema.COL_TITLE, c.title)
            put(SyncSchema.COL_START, c.startMillis)
            put(SyncSchema.COL_DURATION, c.durationMinutes)
            put(SyncSchema.COL_NOTE, c.note)
            put(SyncSchema.COL_REPEAT, c.repeat)
            put(SyncSchema.COL_KIND, c.kind)
            put(SyncSchema.COL_ALL_DAY, if (c.allDay) 1 else 0)
            put(SyncSchema.COL_LOCATION, c.location)
            put(SyncSchema.COL_RRULE, c.rrule)
            put(SyncSchema.COL_DURATION_RAW, c.durationRaw)
            put(SyncSchema.COL_READ_ONLY, if (c.readOnly) 1 else 0)
            put(SyncSchema.COL_OWNER_DEVICE, c.ownerDevice)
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

    // ---- 系统日历：稳定同步号 ↔ 本机 eventId 映射 ----

    fun loadCalendarMaps(db: SQLiteDatabase): List<CalendarMapRow> {
        val out = ArrayList<CalendarMapRow>()
        try {
            db.rawQuery("SELECT * FROM ${SyncSchema.TABLE_CALENDAR_MAP}", null).use { c ->
                while (c.moveToNext()) {
                    out.add(
                        CalendarMapRow(
                            todoId = c.getString(c.getColumnIndexOrThrow(SyncSchema.COL_TODO_ID)),
                            eventId = c.getLong(c.getColumnIndexOrThrow(SyncSchema.COL_MAP_EVENT_ID)),
                            calendarId = c.getLong(c.getColumnIndexOrThrow(SyncSchema.COL_MAP_CALENDAR_ID)),
                            originKey = c.getString(c.getColumnIndexOrThrow(SyncSchema.COL_MAP_ORIGIN_KEY)) ?: "",
                            ownerLocal = c.getInt(c.getColumnIndexOrThrow(SyncSchema.COL_MAP_OWNER_LOCAL)) == 1,
                            readOnly = c.getInt(c.getColumnIndexOrThrow(SyncSchema.COL_MAP_READ_ONLY)) == 1,
                            appliedHash = c.getString(c.getColumnIndexOrThrow(SyncSchema.COL_MAP_APPLIED_HASH)) ?: ""
                        )
                    )
                }
            }
        } catch (e: Exception) {
            android.util.Log.w("SyncStore", "读同步日历映射失败：${e.javaClass.simpleName}")
        }
        return out
    }

    fun saveCalendarMap(db: SQLiteDatabase, row: CalendarMapRow) {
        val values = ContentValues().apply {
            put(SyncSchema.COL_TODO_ID, row.todoId)
            put(SyncSchema.COL_MAP_EVENT_ID, row.eventId)
            put(SyncSchema.COL_MAP_CALENDAR_ID, row.calendarId)
            put(SyncSchema.COL_MAP_ORIGIN_KEY, row.originKey)
            put(SyncSchema.COL_MAP_OWNER_LOCAL, if (row.ownerLocal) 1 else 0)
            put(SyncSchema.COL_MAP_READ_ONLY, if (row.readOnly) 1 else 0)
            put(SyncSchema.COL_MAP_APPLIED_HASH, row.appliedHash)
        }
        db.insertWithOnConflict(SyncSchema.TABLE_CALENDAR_MAP, null, values, SQLiteDatabase.CONFLICT_REPLACE)
    }

    fun clearCalendarMaps(db: SQLiteDatabase) {
        db.delete(SyncSchema.TABLE_CALENDAR_MAP, null, null)
    }

    /**
     * 首次认领改了规范同步号时，日历映射行也要跟着改名（否则本机原件会被当成「没映射的记录」，
     * 远程结论会再落一份镜像）。目标已有映射时：优先保留本机原件那条（ownerLocal）。
     */
    fun rekeyCalendarMap(db: SQLiteDatabase, from: String, to: String) {
        if (from == to || from.isBlank()) return
        try {
            val rows = loadCalendarMaps(db)
            val src = rows.firstOrNull { it.todoId == from } ?: return
            val dst = rows.firstOrNull { it.todoId == to }
            db.delete(SyncSchema.TABLE_CALENDAR_MAP, "${SyncSchema.COL_TODO_ID} IN (?, ?)", arrayOf(from, to))
            if (dst == null || src.ownerLocal || !dst.ownerLocal) {
                saveCalendarMap(db, src.copy(todoId = to))
            } else {
                saveCalendarMap(db, dst.copy(todoId = to))
            }
        } catch (e: Exception) {
            android.util.Log.w("SyncStore", "rekey 日历映射失败：${e.javaClass.simpleName}")
        }
    }

    fun addPendingEvent(db: SQLiteDatabase, todoId: String) {
        val values = ContentValues().apply { put(SyncSchema.COL_TODO_ID, todoId) }
        db.insertWithOnConflict(SyncSchema.TABLE_PENDING_EVENTS, null, values, SQLiteDatabase.CONFLICT_IGNORE)
    }

    fun removePendingEvent(db: SQLiteDatabase, todoId: String) {
        db.delete(SyncSchema.TABLE_PENDING_EVENTS, "${SyncSchema.COL_TODO_ID} = ?", arrayOf(todoId))
    }

    fun pendingEventIds(db: SQLiteDatabase): List<String> {
        val out = ArrayList<String>()
        db.rawQuery("SELECT ${SyncSchema.COL_TODO_ID} FROM ${SyncSchema.TABLE_PENDING_EVENTS} ORDER BY 1", null)
            .use { c -> while (c.moveToNext()) out.add(c.getString(0)) }
        return out
    }

    fun clearPendingEvents(db: SQLiteDatabase) {
        db.delete(SyncSchema.TABLE_PENDING_EVENTS, null, null)
    }
}

/** 一条系统日历记录的本地映射。ownerLocal=true 表示本机有它的原件（不在「同步日程」里），
 *  false 表示它是「同步日程」里的镜像；镜像永远不产生本地版本。 */
data class CalendarMapRow(
    val todoId: String,
    val eventId: Long = -1L,
    val calendarId: Long = -1L,
    val originKey: String = "",
    val ownerLocal: Boolean = false,
    val readOnly: Boolean = false,
    val appliedHash: String = ""
)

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
        // 日历映射也要跟着规范号走（范围 all 的首次认领）
        SyncDb.rekeyCalendarMap(db, from, to)
    }

    fun pendingIds(): List<String> = SyncDb.pendingIds(database())
    fun orphanIds(): List<Long> = SyncDb.orphanIds(database())
    fun calendarMaps(): List<CalendarMapRow> = SyncDb.loadCalendarMaps(database())
    fun pendingEventIds(): List<String> = SyncDb.pendingEventIds(database())
}
