package com.bellnote.data

import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import android.util.Log
import com.bellnote.sync.SyncGate
import com.bellnote.sync.SyncIds
import com.bellnote.sync.SyncLocalHook
import com.bellnote.sync.SyncSchema
import com.bellnote.sync.SyncWriteRejectedException
import com.bellnote.sync.TodoContent

/**
 * 本地账本里的一条待办：ntfy 发过来、或手动/截图加进日历的东西。
 * 这份账就是「ntfy 发的清单」的真身，定时对账拿它和日历比。
 *
 * syncId 是跨设备同步用的稳定全局编号（随机 128 位），不等于本机自增 id / eventId。
 */
data class LocalTodo(
    val id: Long,
    val title: String,
    val startMillis: Long,
    val durationMinutes: Int,
    val note: String?,
    val repeat: RepeatRule,
    val eventId: Long,
    val source: String,
    val syncId: String = "",
    val status: String = STATUS_ACTIVE,
    /** 全天（3.22.4 起入账；旧账本行缺列按 false）。 */
    val allDay: Boolean = false
) {
    fun toSpec(): TodoSpec = TodoSpec(
        title = title,
        startMillis = startMillis,
        durationMinutes = durationMinutes,
        note = note,
        repeat = repeat,
        allDay = allDay
    )
}

private const val DB_NAME = "bellnote_todos.db"
private const val DB_VERSION = 5
private const val TABLE = "todos"

private const val COL_ID = "id"
private const val COL_TITLE = "title"
private const val COL_START = "start_millis"
private const val COL_DURATION = "duration_minutes"
private const val COL_NOTE = "note"
private const val COL_REPEAT = "repeat_rule"
private const val COL_EVENT_ID = "event_id"
private const val COL_STATUS = "status"
private const val COL_SOURCE = "source"
private const val COL_CREATED = "created_at"
private const val COL_UPDATED = "updated_at"
private const val COL_SYNC_ID = "sync_id"
private const val COL_ALL_DAY = "all_day"

/**
 * 账本升级的纯决策（可在 JVM 单测里跑，不依赖 Android SQLite）：
 * 只在列不存在时才发 ALTER，重复进入 / 失败后重试不会报 duplicate column；
 * 旧行由 `NOT NULL DEFAULT 0` 读成 false。SQLiteOpenHelper 会把 onUpgrade 放在事务里，
 * 任何一条抛错整段回滚，不留半套。
 */
internal object TodoStoreMigrator {
    const val VERSION = DB_VERSION

    fun addAllDayColumnSql(existingColumns: Set<String>): String? {
        if (COL_ALL_DAY in existingColumns) return null
        return "ALTER TABLE $TABLE ADD COLUMN $COL_ALL_DAY INTEGER NOT NULL DEFAULT 0"
    }
}

const val STATUS_ACTIVE = "active"
const val STATUS_DELETED = "deleted"

/** 来源，只用于展示和排查。 */
const val SOURCE_NTFY = "ntfy"
const val SOURCE_MANUAL = "manual"
const val SOURCE_SHOT = "shot"
const val SOURCE_BASELINE = "baseline"
const val SOURCE_SYNC = "sync"

/** 本地账本：ntfy 发过来的清单落在这里，写日历成功与否都记一笔。 */
class TodoStore(context: Context) {

    private val appContext: Context = context.applicationContext

    // 全 App 共用一个 SQLiteOpenHelper：每次 new 一个会各开一个连接池，跑几次对账就泄漏一堆
    private val helper: Helper = sharedHelper(appContext)

    @Synchronized
    fun count(): Int = try {
        helper.readableDatabase.rawQuery("SELECT COUNT(*) FROM $TABLE", null).use { cursor ->
            if (cursor.moveToFirst()) cursor.getInt(0) else 0
        }
    } catch (e: Exception) {
        Log.w(TAG, "统计本地账本失败", e)
        0
    }

    /** 当前「应该有」的全部条目，按时间升序。 */
    @Synchronized
    fun all(): List<LocalTodo> = try {
        helper.readableDatabase.rawQuery(
            "SELECT * FROM $TABLE WHERE $COL_STATUS = ? ORDER BY $COL_START ASC",
            arrayOf(STATUS_ACTIVE)
        ).use { cursor -> collect(cursor) }
    } catch (e: Exception) {
        Log.w(TAG, "读取本地账本失败", e)
        emptyList()
    }

    /** 全部账本行（含已删除的墓碑行），给同步 bootstrap 用（M6：删掉的同一条也能首认领）。 */
    @Synchronized
    fun allWithDeleted(): List<LocalTodo> = try {
        helper.readableDatabase.rawQuery("SELECT * FROM $TABLE ORDER BY $COL_ID ASC", null).use { cursor ->
            collect(cursor)
        }
    } catch (e: Exception) {
        Log.w(TAG, "读取全部本地账本失败", e)
        emptyList()
    }

    /**
     * 没有日历读取权限时的替身：日历查不了，只能按本地账本找出「要删/要改」的那几条。
     *
     * 条件与 CalendarRepository.findOwnEvents 对齐：标题一致（TitleKey.same）+ 30 分钟窗口；
     * 只返回还有 eventId 的活条目——没 eventId 就没法按 id 去日历里删。
     */
    @Synchronized
    fun findActive(
        title: String?,
        targetMillis: Long?,
        notAfterCreated: Long? = null
    ): List<LocalTodo> {
        val wanted = title?.trim().orEmpty()
        if (wanted.isEmpty() && targetMillis == null) return emptyList()
        val args = mutableListOf(STATUS_ACTIVE)
        val sql = StringBuilder("SELECT * FROM $TABLE WHERE $COL_STATUS = ? AND $COL_EVENT_ID > 0")
        if (targetMillis != null) {
            val range = DeleteWindow.rangeOf(targetMillis)
            sql.append(" AND $COL_START >= ? AND $COL_START <= ?")
            args.add(range.first.toString())
            args.add(range.last.toString())
        }
        if (notAfterCreated != null) {
            sql.append(" AND $COL_CREATED <= ?")
            args.add(notAfterCreated.toString())
        }
        sql.append(" ORDER BY $COL_START ASC")
        return try {
            helper.readableDatabase.rawQuery(sql.toString(), args.toTypedArray()).use { cursor ->
                collect(cursor).filter { wanted.isEmpty() || TitleKey.same(it.title, wanted) }
            }
        } catch (e: Exception) {
            Log.w(TAG, "按本地账本查找条目失败", e)
            emptyList()
        }
    }

    /** 写日历成功后记一笔；同标题同时间视为同一条，重复推送不会变成两条。 */
    @Synchronized
    fun record(spec: TodoSpec, eventId: Long, source: String) = SyncGate.withLock<Unit> {
        var wroteVersion = false
        try {
            val db = helper.writableDatabase
            val now = System.currentTimeMillis()
            val content = TodoContent(
                spec.title, spec.startMillis, spec.durationMinutes, spec.note, spec.repeat.name, true,
                allDay = spec.allDay
            ).normalized()
            db.beginTransaction()
            try {
                val existing = findActiveRow(db, spec.title, spec.startMillis)
                // M1：同一 eventId 绝不再绑到第二个活跃账本行（日历查重返回了别人已绑的事件时，宁可不绑）
                val safeEventId = if (eventId > 0 && otherActiveUsesEventId(db, eventId, existing?.id ?: -1L)) {
                    -1L
                } else {
                    eventId
                }
                val values = ContentValues().apply {
                    put(COL_TITLE, spec.title)
                    put(COL_START, spec.startMillis)
                    put(COL_DURATION, spec.durationMinutes)
                    put(COL_NOTE, spec.note)
                    put(COL_REPEAT, spec.repeat.name)
                    put(COL_ALL_DAY, if (spec.allDay) 1 else 0)
                    put(COL_STATUS, STATUS_ACTIVE)
                    put(COL_SOURCE, source)
                    put(COL_UPDATED, now)
                }
                if (safeEventId > 0) values.put(COL_EVENT_ID, safeEventId)
                if (existing != null) {
                    db.update(TABLE, values, "$COL_ID = ?", arrayOf(existing.id.toString()))
                    val syncId = ensureSyncId(db, existing.id, existing.syncId)
                    wroteVersion = SyncLocalHook.onUpsert(appContext, db, syncId, content) || wroteVersion
                } else {
                    values.put(COL_CREATED, now)
                    if (safeEventId <= 0) values.put(COL_EVENT_ID, -1L)
                    val syncId = SyncIds.newId()
                    values.put(COL_SYNC_ID, syncId)
                    val rowId = db.insert(TABLE, null, values)
                    if (rowId > 0) wroteVersion = SyncLocalHook.onUpsert(appContext, db, syncId, content) || wroteVersion
                }
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
            // 只有本地写事务真的提交且生成了新版本，才自动请求一次联网同步（远端落库不回声）
            if (wroteVersion) com.bellnote.sync.SyncAutoSync.request(appContext)
        } catch (e: SyncWriteRejectedException) {
            // 冲突未选 / 版本写失败：账本事务已回滚，把失败如实抛给调用处（H3 / M5）
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "写本地账本失败", e)
        }
    }

    /** 编辑页改了某条事件，按 eventId 同步本地账。 */
    @Synchronized
    fun updateByEventId(eventId: Long, spec: TodoSpec) = SyncGate.withLock<Unit> {
        if (eventId <= 0) return
        var wroteVersion = false
        try {
            val db = helper.writableDatabase
            val content = TodoContent(
                spec.title, spec.startMillis, spec.durationMinutes, spec.note, spec.repeat.name, true,
                allDay = spec.allDay
            ).normalized()
            db.beginTransaction()
            try {
                val rows = queryRows(db, "$COL_EVENT_ID = ?", arrayOf(eventId.toString()))
                val values = ContentValues().apply {
                    put(COL_TITLE, spec.title)
                    put(COL_START, spec.startMillis)
                    put(COL_DURATION, spec.durationMinutes)
                    put(COL_NOTE, spec.note)
                    put(COL_REPEAT, spec.repeat.name)
                    put(COL_ALL_DAY, if (spec.allDay) 1 else 0)
                    put(COL_UPDATED, System.currentTimeMillis())
                }
                db.update(TABLE, values, "$COL_EVENT_ID = ?", arrayOf(eventId.toString()))
                for (row in rows) {
                    if (row.status != STATUS_ACTIVE) continue
                    val syncId = ensureSyncId(db, row.id, row.syncId)
                    wroteVersion = SyncLocalHook.onUpsert(appContext, db, syncId, content) || wroteVersion
                }
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
            if (wroteVersion) com.bellnote.sync.SyncAutoSync.request(appContext)
        } catch (e: SyncWriteRejectedException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "按 eventId 更新本地账失败", e)
        }
    }

    /** 补齐缺失后把新 eventId 回写到本地账。eventId 不进同步范围，所以不产生版本。 */
    @Synchronized
    fun attachEventId(localId: Long, eventId: Long) = SyncGate.withLock<Unit> {
        if (localId <= 0 || eventId <= 0) return
        try {
            val db = helper.writableDatabase
            // M1：这个事件号若已属于另一条活跃账本行，就不绑（保持「活跃行 eventId 唯一」）
            if (otherActiveUsesEventId(db, eventId, localId)) {
                Log.w(TAG, "attachEventId 跳过：eventId 已被其它活跃账本行占用")
                return
            }
            val values = ContentValues().apply {
                put(COL_EVENT_ID, eventId)
                put(COL_UPDATED, System.currentTimeMillis())
            }
            db.update(TABLE, values, "$COL_ID = ?", arrayOf(localId.toString()))
        } catch (e: Exception) {
            Log.w(TAG, "回写 eventId 失败", e)
        }
    }

    /**
     * 物理删掉很久以前标记为删除的记录，避免账本无限变长。
     * 同步版本表（sync_versions）里的墓碑版本不受影响 —— 它不在这张表里。
     */
    @Synchronized
    fun pruneDeleted(olderThanMillis: Long): Int = SyncGate.withLock<Int> {
        try {
            val cutoff = System.currentTimeMillis() - olderThanMillis
            helper.writableDatabase.delete(
                TABLE,
                "$COL_STATUS = ? AND $COL_UPDATED < ?",
                arrayOf(STATUS_DELETED, cutoff.toString())
            )
        } catch (e: Exception) {
            Log.w(TAG, "清理旧账失败", e)
            0
        }
    }

    @Synchronized
    fun markDeletedByIds(localIds: Collection<Long>) = SyncGate.withLock<Unit> {
        val ids = localIds.filter { it > 0 }
        if (ids.isEmpty()) return
        var wroteVersion = false
        try {
            val db = helper.writableDatabase
            val args = ids.map { it.toString() }.toTypedArray()
            val placeholders = args.joinToString(",") { "?" }
            db.beginTransaction()
            try {
                val rows = queryRows(db, "$COL_ID IN ($placeholders) AND $COL_STATUS = ?", args + STATUS_ACTIVE)
                val values = ContentValues().apply {
                    put(COL_STATUS, STATUS_DELETED)
                    put(COL_UPDATED, System.currentTimeMillis())
                }
                db.update(TABLE, values, "$COL_ID IN ($placeholders)", args)
                for (row in rows) {
                    val syncId = ensureSyncId(db, row.id, row.syncId)
                    wroteVersion = SyncLocalHook.onDelete(appContext, db, syncId, contentOf(row)) || wroteVersion
                    com.bellnote.sync.SyncPrefs.markDeletedForever(appContext, syncId)
                }
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
            if (wroteVersion) com.bellnote.sync.SyncAutoSync.request(appContext)
        } catch (e: SyncWriteRejectedException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "按 id 标记删除失败", e)
        }
    }

    @Synchronized
    fun markDeletedByEventIds(eventIds: Collection<Long>) = SyncGate.withLock<Unit> {
        val ids = eventIds.filter { it > 0 }
        if (ids.isEmpty()) return
        var wroteVersion = false
        try {
            val db = helper.writableDatabase
            val args = ids.map { it.toString() }.toTypedArray()
            val placeholders = args.joinToString(",") { "?" }
            db.beginTransaction()
            try {
                val rows = queryRows(
                    db, "$COL_EVENT_ID IN ($placeholders) AND $COL_STATUS = ?", args + STATUS_ACTIVE
                )
                val values = ContentValues().apply {
                    put(COL_STATUS, STATUS_DELETED)
                    put(COL_UPDATED, System.currentTimeMillis())
                }
                db.update(
                    TABLE, values, "$COL_EVENT_ID IN ($placeholders) AND $COL_STATUS = ?",
                    args + STATUS_ACTIVE
                )
                for (row in rows) {
                    val syncId = ensureSyncId(db, row.id, row.syncId)
                    wroteVersion = SyncLocalHook.onDelete(appContext, db, syncId, contentOf(row)) || wroteVersion
                    com.bellnote.sync.SyncPrefs.markDeletedForever(appContext, syncId)
                }
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
            if (wroteVersion) com.bellnote.sync.SyncAutoSync.request(appContext)
        } catch (e: SyncWriteRejectedException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "按 eventId 标记删除失败", e)
        }
    }

    /**
     * 收到删除指令时同步本地账：标题必须完全一致，给了时间就只删那前后 30 分钟内的那条
     * （和 CalendarRepository.findOwnEvents 用同一个窗口，不然日历删了、账还在，对账会报「多」）。
     * 这样「日历里已经被手动删掉、本地账还留着」的条目也会一起清掉。
     *
     * notAfterMillis：只处理「这条消息发出之前就已经建好」的账。补查会重放旧消息，
     * 没有这道闸的话，一条三天前的删除指令会把老师昨天手工建的同名事件也删掉。
     */
    @Synchronized
    fun markDeletedByTitle(title: String, dayMillis: Long?, notAfterMillis: Long? = null) = SyncGate.withLock<Unit> {
        val wanted = title.trim()
        if (wanted.isEmpty()) return
        var wroteVersion = false
        try {
            val db = helper.writableDatabase
            val args = mutableListOf(wanted)
            val selection = StringBuilder("$COL_TITLE = ? AND $COL_STATUS = ?")
            args.add(STATUS_ACTIVE)
            if (dayMillis != null) {
                val range = DeleteWindow.rangeOf(dayMillis)
                selection.append(" AND $COL_START >= ? AND $COL_START <= ?")
                args.add(range.first.toString())
                args.add(range.last.toString())
            }
            if (notAfterMillis != null) {
                selection.append(" AND $COL_CREATED <= ?")
                args.add(notAfterMillis.toString())
            }
            db.beginTransaction()
            try {
                val rows = queryRows(db, selection.toString(), args.toTypedArray())
                val values = ContentValues().apply {
                    put(COL_STATUS, STATUS_DELETED)
                    put(COL_UPDATED, System.currentTimeMillis())
                }
                db.update(TABLE, values, selection.toString(), args.toTypedArray())
                for (row in rows) {
                    val syncId = ensureSyncId(db, row.id, row.syncId)
                    wroteVersion = SyncLocalHook.onDelete(appContext, db, syncId, contentOf(row)) || wroteVersion
                    com.bellnote.sync.SyncPrefs.markDeletedForever(appContext, syncId)
                }
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
            if (wroteVersion) com.bellnote.sync.SyncAutoSync.request(appContext)
        } catch (e: SyncWriteRejectedException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "按标题标记删除失败", e)
        }
    }

    /** 这条账是什么时候建的（epoch millis）；没有这条账返回 null。 */
    @Synchronized
    fun createdAtOfEvent(eventId: Long): Long? = try {
        helper.readableDatabase.rawQuery(
            "SELECT $COL_CREATED FROM $TABLE WHERE $COL_EVENT_ID = ? ORDER BY $COL_ID DESC LIMIT 1",
            arrayOf(eventId.toString())
        ).use { cursor -> if (cursor.moveToFirst()) cursor.getLong(0) else null }
    } catch (e: Exception) {
        Log.w(TAG, "查账本创建时间失败", e)
        null
    }

    // ---------------- 同步落库用（不产生回声版本） ----------------

    /** 按稳定全局编号找账本行（优先还在的）。只给同步适配层用。 */
    @Synchronized
    fun findBySyncId(syncId: String): LocalTodo? = try {
        if (syncId.isBlank()) {
            null
        } else {
            helper.readableDatabase.rawQuery(
                "SELECT * FROM $TABLE WHERE $COL_SYNC_ID = ? " +
                    "ORDER BY CASE WHEN $COL_STATUS = ? THEN 0 ELSE 1 END, $COL_ID DESC LIMIT 1",
                arrayOf(syncId, STATUS_ACTIVE)
            ).use { cursor -> collect(cursor).firstOrNull() }
        }
    } catch (e: Exception) {
        Log.w(TAG, "按同步编号找账本失败", e)
        null
    }

    /**
     * 远端版本落到本机账本：按 syncId 新建或更新，不生成新的同步版本（不回写版本表 → 不产生回声）。
     * 日历由同步适配层先走 CalendarRepository 写完，再把新的 eventId 传进来。
     * M1：传入的 eventId 若已属于另一条活跃账本行，这里不绑（宁可不绑，也不共用）。
     */
    @Synchronized
    fun applyRemoteUpsert(syncId: String, spec: TodoSpec, eventId: Long): Long = SyncGate.withLock<Long> {
        if (syncId.isBlank()) return -1L
        try {
            val db = helper.writableDatabase
            val now = System.currentTimeMillis()
            val existing = findBySyncId(syncId)
            val safeEventId = if (eventId > 0 && otherActiveUsesEventId(db, eventId, existing?.id ?: -1L)) {
                -1L
            } else {
                eventId
            }
            if (existing != null) {
                val values = ContentValues().apply {
                    put(COL_TITLE, spec.title)
                    put(COL_START, spec.startMillis)
                    put(COL_DURATION, spec.durationMinutes)
                    put(COL_NOTE, spec.note)
                    put(COL_REPEAT, spec.repeat.name)
                    put(COL_ALL_DAY, if (spec.allDay) 1 else 0)
                    put(COL_STATUS, STATUS_ACTIVE)
                    put(COL_UPDATED, now)
                    if (safeEventId > 0) put(COL_EVENT_ID, safeEventId)
                }
                db.update(TABLE, values, "$COL_ID = ?", arrayOf(existing.id.toString()))
                existing.id
            } else {
                val values = ContentValues().apply {
                    put(COL_TITLE, spec.title)
                    put(COL_START, spec.startMillis)
                    put(COL_DURATION, spec.durationMinutes)
                    put(COL_NOTE, spec.note)
                    put(COL_REPEAT, spec.repeat.name)
                    put(COL_ALL_DAY, if (spec.allDay) 1 else 0)
                    put(COL_STATUS, STATUS_ACTIVE)
                    put(COL_SOURCE, SOURCE_SYNC)
                    put(COL_CREATED, now)
                    put(COL_UPDATED, now)
                    put(COL_EVENT_ID, if (safeEventId > 0) safeEventId else -1L)
                    put(COL_SYNC_ID, syncId)
                }
                db.insert(TABLE, null, values)
            }
        } catch (e: Exception) {
            Log.w(TAG, "同步落账失败", e)
            -1L
        }
    }

    /** 远端版本说「删了」：把本机账本行标成已删除，不产生回声版本。 */
    @Synchronized
    fun applyRemoteDelete(syncId: String): Int = SyncGate.withLock<Int> {
        if (syncId.isBlank()) return 0
        try {
            val values = ContentValues().apply {
                put(COL_STATUS, STATUS_DELETED)
                put(COL_UPDATED, System.currentTimeMillis())
            }
            helper.writableDatabase.update(
                TABLE, values, "$COL_SYNC_ID = ? AND $COL_STATUS = ?", arrayOf(syncId, STATUS_ACTIVE)
            )
        } catch (e: Exception) {
            Log.w(TAG, "同步删除落账失败", e)
            0
        }
    }

    /** 活跃账本行已经绑定的全部 eventId（M1：活跃行之间绝不能共用）。 */
    @Synchronized
    fun activeEventIds(): Set<Long> = try {
        val out = HashSet<Long>()
        helper.readableDatabase.rawQuery(
            "SELECT $COL_EVENT_ID FROM $TABLE WHERE $COL_STATUS = ? AND $COL_EVENT_ID > 0",
            arrayOf(STATUS_ACTIVE)
        ).use { c -> while (c.moveToNext()) out.add(c.getLong(0)) }
        out
    } catch (e: Exception) {
        Log.w(TAG, "读活跃 eventId 失败", e)
        emptySet()
    }

    /** 同步层专用：把某条的 eventId 清成 -1（复活前清旧号），返回旧号。 */
    @Synchronized
    fun clearEventIdForSync(syncId: String): Long = SyncGate.withLock<Long> {
        try {
            val row = findBySyncId(syncId) ?: return 0L
            val old = row.eventId
            if (old > 0) {
                val values = ContentValues().apply {
                    put(COL_EVENT_ID, -1L)
                    put(COL_UPDATED, System.currentTimeMillis())
                }
                helper.writableDatabase.update(TABLE, values, "$COL_ID = ?", arrayOf(row.id.toString()))
            }
            old
        } catch (e: Exception) {
            Log.w(TAG, "清 eventId 失败", e)
            0L
        }
    }

    /** 同步日历写成功后回写新 eventId（不产版本）；已被别的活跃行占用则拒绑并返回 false。 */
    @Synchronized
    fun setEventIdForSync(syncId: String, eventId: Long): Boolean = SyncGate.withLock<Boolean> {
        if (eventId <= 0) return false
        try {
            val db = helper.writableDatabase
            val row = findBySyncId(syncId) ?: return false
            if (otherActiveUsesEventId(db, eventId, row.id)) return false
            val values = ContentValues().apply {
                put(COL_EVENT_ID, eventId)
                put(COL_UPDATED, System.currentTimeMillis())
            }
            db.update(TABLE, values, "$COL_ID = ?", arrayOf(row.id.toString()))
            true
        } catch (e: Exception) {
            Log.w(TAG, "回写 eventId 失败", e)
            false
        }
    }

    /** 某条活跃账本行当前是不是「同步冲突未选」——给 UI/收件处做前置提示用。 */
    @Synchronized
    fun syncConflictForEvent(eventId: Long): Boolean = SyncGate.withLock {
        try {
            val ids = findLocalIdsByEventId(helper.readableDatabase, eventId)
            ids.any { id -> com.bellnote.sync.SyncConflictQuery.isConflicting(this, id) }
        } catch (e: Exception) {
            false
        }
    }

    private fun findLocalIdsByEventId(db: SQLiteDatabase, eventId: Long): List<Long> {
        val out = ArrayList<Long>()
        db.rawQuery(
            "SELECT $COL_ID FROM $TABLE WHERE $COL_EVENT_ID = ? AND $COL_STATUS = ?",
            arrayOf(eventId.toString(), STATUS_ACTIVE)
        ).use { c -> while (c.moveToNext()) out.add(c.getLong(0)) }
        return out
    }

    /** 同步层与账本共用同一个 SQLite 库/事务。仅模块内使用。 */
    internal fun syncWritableDatabase(): SQLiteDatabase = helper.writableDatabase

    /** 某个 eventId 当前绑着的活跃账本行（M1 后最多一条）；找不到返回 null。 */
    @Synchronized
    fun activeByEventId(eventId: Long): LocalTodo? = try {
        if (eventId <= 0) {
            null
        } else {
            helper.readableDatabase.rawQuery(
                "SELECT * FROM $TABLE WHERE $COL_EVENT_ID = ? AND $COL_STATUS = ? ORDER BY $COL_ID DESC LIMIT 1",
                arrayOf(eventId.toString(), STATUS_ACTIVE)
            ).use { cursor -> collect(cursor).firstOrNull() }
        }
    } catch (e: Exception) {
        Log.w(TAG, "按 eventId 找活跃账本行失败", e)
        null
    }

    /** 某条账本行（本机自增 id）对应的稳定编号；找不到返回 null。 */
    @Synchronized
    fun syncIdOf(localId: Long): String? = try {
        helper.readableDatabase.rawQuery(
            "SELECT $COL_SYNC_ID FROM $TABLE WHERE $COL_ID = ?", arrayOf(localId.toString())
        ).use { c -> if (c.moveToFirst()) c.getString(0).orEmpty().ifBlank { null } else null }
    } catch (e: Exception) {
        null
    }

    // ---------------- 内部实现 ----------------

    private fun queryRows(db: SQLiteDatabase, selection: String, args: Array<String>): List<LocalTodo> =
        db.rawQuery("SELECT * FROM $TABLE WHERE $selection", args).use { cursor -> collect(cursor) }

    private fun findActiveRow(db: SQLiteDatabase, title: String, startMillis: Long): LocalTodo? = try {
        db.rawQuery(
            "SELECT * FROM $TABLE WHERE $COL_TITLE = ? AND $COL_START = ? AND $COL_STATUS = ? " +
                "ORDER BY $COL_ID DESC LIMIT 1",
            arrayOf(title.trim(), startMillis.toString(), STATUS_ACTIVE)
        ).use { cursor -> collect(cursor).firstOrNull() }
    } catch (e: Exception) {
        Log.w(TAG, "查重失败", e)
        null
    }

    /** 这个 eventId 是否已经被「除 exceptLocalId 之外」的活跃账本行绑着（M1）。 */
    private fun otherActiveUsesEventId(db: SQLiteDatabase, eventId: Long, exceptLocalId: Long): Boolean {
        if (eventId <= 0) return false
        return try {
            db.rawQuery(
                "SELECT COUNT(*) FROM $TABLE WHERE $COL_EVENT_ID = ? AND $COL_STATUS = ? AND $COL_ID <> ?",
                arrayOf(eventId.toString(), STATUS_ACTIVE, exceptLocalId.toString())
            ).use { c -> c.moveToFirst() && c.getInt(0) > 0 }
        } catch (e: Exception) {
            false
        }
    }

    private fun contentOf(row: LocalTodo): TodoContent =
        TodoContent(
            row.title, row.startMillis, row.durationMinutes, row.note, row.repeat.name, true,
            allDay = row.allDay
        ).normalized()

    /** 老账行没有同步编号时补一个稳定编号（只写 sync_id，不改别的字段）。 */
    private fun ensureSyncId(db: SQLiteDatabase, localId: Long, current: String): String {
        if (current.isNotBlank()) return current
        val fresh = SyncIds.newId()
        try {
            val values = ContentValues().apply { put(COL_SYNC_ID, fresh) }
            db.update(TABLE, values, "$COL_ID = ?", arrayOf(localId.toString()))
        } catch (e: Exception) {
            Log.w(TAG, "补同步编号失败", e)
        }
        return fresh
    }

    private fun collect(cursor: Cursor): List<LocalTodo> {
        val out = mutableListOf<LocalTodo>()
        val idIdx = cursor.getColumnIndex(COL_ID)
        val titleIdx = cursor.getColumnIndex(COL_TITLE)
        val startIdx = cursor.getColumnIndex(COL_START)
        val durationIdx = cursor.getColumnIndex(COL_DURATION)
        val noteIdx = cursor.getColumnIndex(COL_NOTE)
        val repeatIdx = cursor.getColumnIndex(COL_REPEAT)
        val eventIdx = cursor.getColumnIndex(COL_EVENT_ID)
        val sourceIdx = cursor.getColumnIndex(COL_SOURCE)
        val syncIdx = cursor.getColumnIndex(COL_SYNC_ID)
        val statusIdx = cursor.getColumnIndex(COL_STATUS)
        val allDayIdx = cursor.getColumnIndex(COL_ALL_DAY)
        while (cursor.moveToNext()) {
            if (idIdx < 0 || startIdx < 0) continue
            out.add(
                LocalTodo(
                    id = cursor.getLong(idIdx),
                    title = if (titleIdx >= 0) cursor.getString(titleIdx).orEmpty() else "",
                    startMillis = cursor.getLong(startIdx),
                    durationMinutes = if (durationIdx >= 0) cursor.getInt(durationIdx) else DEFAULT_DURATION_MINUTES,
                    note = if (noteIdx >= 0) cursor.getString(noteIdx) else null,
                    repeat = RepeatRule.fromRaw(if (repeatIdx >= 0) cursor.getString(repeatIdx) else null),
                    eventId = if (eventIdx >= 0) cursor.getLong(eventIdx) else -1L,
                    source = if (sourceIdx >= 0) cursor.getString(sourceIdx).orEmpty() else SOURCE_NTFY,
                    syncId = if (syncIdx >= 0) cursor.getString(syncIdx).orEmpty() else "",
                    status = if (statusIdx >= 0) {
                        cursor.getString(statusIdx).orEmpty().ifEmpty { STATUS_ACTIVE }
                    } else {
                        STATUS_ACTIVE
                    },
                    allDay = allDayIdx >= 0 && !cursor.isNull(allDayIdx) && cursor.getInt(allDayIdx) == 1
                )
            )
        }
        return out
    }

    private class Helper(context: Context) : SQLiteOpenHelper(context, DB_NAME, null, DB_VERSION) {

        override fun onCreate(db: SQLiteDatabase) {
            db.execSQL(
                """
                CREATE TABLE $TABLE (
                    $COL_ID INTEGER PRIMARY KEY AUTOINCREMENT,
                    $COL_TITLE TEXT NOT NULL,
                    $COL_START INTEGER NOT NULL,
                    $COL_DURATION INTEGER NOT NULL DEFAULT 5,
                    $COL_NOTE TEXT,
                    $COL_REPEAT TEXT NOT NULL DEFAULT 'NONE',
                    $COL_EVENT_ID INTEGER NOT NULL DEFAULT -1,
                    $COL_STATUS TEXT NOT NULL DEFAULT '$STATUS_ACTIVE',
                    $COL_SOURCE TEXT NOT NULL DEFAULT '$SOURCE_NTFY',
                    $COL_CREATED INTEGER NOT NULL DEFAULT 0,
                    $COL_UPDATED INTEGER NOT NULL DEFAULT 0,
                    $COL_SYNC_ID TEXT NOT NULL DEFAULT '',
                    $COL_ALL_DAY INTEGER NOT NULL DEFAULT 0
                )
                """.trimIndent()
            )
            db.execSQL("CREATE INDEX idx_todos_start ON $TABLE($COL_START)")
            SyncSchema.apply(db)
        }

        override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
            if (oldVersion < 2) {
                db.execSQL("ALTER TABLE $TABLE ADD COLUMN $COL_SYNC_ID TEXT NOT NULL DEFAULT ''")
                SyncSchema.apply(db)
                // 给已有账本（含已经删除的行）补稳定全局编号；条数、字段、eventId 一律不动。
                val ids = ArrayList<Long>()
                try {
                    db.rawQuery(
                        "SELECT $COL_ID FROM $TABLE WHERE $COL_SYNC_ID IS NULL OR $COL_SYNC_ID = ''",
                        null
                    ).use { cursor ->
                        while (cursor.moveToNext()) ids.add(cursor.getLong(0))
                    }
                } catch (e: Exception) {
                    Log.w(TAG, "迁移：读旧账编号失败", e)
                }
                for (id in ids) {
                    val values = ContentValues().apply { put(COL_SYNC_ID, SyncIds.newId()) }
                    try {
                        db.update(TABLE, values, "$COL_ID = ?", arrayOf(id.toString()))
                    } catch (e: Exception) {
                        Log.w(TAG, "迁移：补同步编号失败", e)
                    }
                }
            }
            if (oldVersion < 3) {
                // v3：日历待重试队列 + 复活孤儿事件队列（H4 / M3），只加表不动已有数据。
                SyncSchema.apply(db)
            }
            if (oldVersion < 4) {
                // v4：同步范围可选——sync_versions 只加列（默认 bellnote）、新日历映射/待重试表。只加不删。
                SyncSchema.apply(db)
            }
            if (oldVersion < 5) {
                // v5：账本记全天。旧行由 DEFAULT 0 读成 false；列已存在（上次失败后重试）就不重复加。
                val existing = HashSet<String>()
                try {
                    db.rawQuery("PRAGMA table_info($TABLE)", null).use { cursor ->
                        val nameIdx = cursor.getColumnIndex("name")
                        while (cursor.moveToNext()) {
                            if (nameIdx >= 0) existing.add(cursor.getString(nameIdx).orEmpty())
                        }
                    }
                } catch (e: Exception) {
                    // 读不到表结构时按「列不存在」处理：ALTER 真遇到重复列会抛错，整段升级事务回滚，不会半套。
                    Log.w(TAG, "迁移：读账本列失败", e)
                }
                TodoStoreMigrator.addAllDayColumnSql(existing)?.let { db.execSQL(it) }
            }
        }
    }

    companion object {
        private const val TAG = "TodoStore"

        @Volatile
        private var shared: Helper? = null

        private fun sharedHelper(context: Context): Helper =
            shared ?: synchronized(this) {
                shared ?: Helper(context).also { shared = it }
            }
    }
}
