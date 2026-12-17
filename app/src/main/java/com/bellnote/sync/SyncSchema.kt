package com.bellnote.sync

/**
 * 同步版本表（「同步暂存表」）的表结构。与账本在同一个 SQLite 库里，
 * 这样版本号分配、版本写入能和账本改动放进同一个事务。
 *
 * 停用同步时只清这些同步表（版本/映射/队列）+ 同步配置，绝不动 todos 账本和系统日历。
 *
 * 范围可选新增（只加列 / 只加表，不删不改旧数据）：
 *  - sync_versions 多出日历扩展列（kind / all_day / location / rrule / duration_raw / read_only / owner_device）；
 *  - sync_calendar_map：系统日历事件（或镜像）的稳定同步号 ↔ 本机 eventId 映射 + 归属/只读/上次应用摘要；
 *  - sync_pending_calendar_events：系统日程落库（镜像写入）失败的待重试队列。
 */
object SyncSchema {
    const val TABLE = "sync_versions"
    /** 账本已改、系统日历还没确认写成功的待办（H4/M3：下次启动/对账自动重试）。 */
    const val TABLE_PENDING_CALENDAR = "sync_pending_calendar"
    /** 复活时清掉的旧日历事件号，先排队删掉，防止旧事件残留成两份（M3）。 */
    const val TABLE_ORPHAN_EVENTS = "sync_orphan_events"
    /** 系统日历事件（本机原件或「同步日程」镜像）的稳定同步号 ↔ eventId / 归属 / 只读。 */
    const val TABLE_CALENDAR_MAP = "sync_calendar_map"
    /** 系统日程镜像写入失败，待重试。 */
    const val TABLE_PENDING_EVENTS = "sync_pending_calendar_events"

    const val COL_PENDING_TODO_ID = "todo_id"
    const val COL_ORPHAN_EVENT_ID = "event_id"
    const val COL_TODO_ID = "todo_id"
    const val COL_DEVICE_ID = "device_id"
    const val COL_SEQ = "seq"
    const val COL_VECTOR = "vector"
    const val COL_PRESENT = "present"
    const val COL_TITLE = "title"
    const val COL_START = "start_millis"
    const val COL_DURATION = "duration_minutes"
    const val COL_NOTE = "note"
    const val COL_REPEAT = "repeat_rule"
    // ---- 范围可选扩展列 ----
    const val COL_KIND = "kind"
    const val COL_ALL_DAY = "all_day"
    const val COL_LOCATION = "location"
    const val COL_RRULE = "rrule"
    const val COL_DURATION_RAW = "duration_raw"
    const val COL_READ_ONLY = "read_only"
    const val COL_OWNER_DEVICE = "owner_device"

    // ---- sync_calendar_map 列 ----
    const val COL_MAP_EVENT_ID = "event_id"
    const val COL_MAP_CALENDAR_ID = "calendar_id"
    const val COL_MAP_ORIGIN_KEY = "origin_key"
    const val COL_MAP_OWNER_LOCAL = "owner_local"
    const val COL_MAP_READ_ONLY = "read_only"
    const val COL_MAP_APPLIED_HASH = "applied_hash"

    /** 旧库升上来时要补的列（只 ADD COLUMN；新库建表时已带这些列，检查后跳过）。 */
    val EXTRA_VERSION_COLUMNS: List<Pair<String, String>> = listOf(
        COL_KIND to "TEXT NOT NULL DEFAULT 'bellnote'",
        COL_ALL_DAY to "INTEGER NOT NULL DEFAULT 0",
        COL_LOCATION to "TEXT",
        COL_RRULE to "TEXT",
        COL_DURATION_RAW to "TEXT",
        COL_READ_ONLY to "INTEGER NOT NULL DEFAULT 0",
        COL_OWNER_DEVICE to "TEXT NOT NULL DEFAULT ''"
    )

    val STATEMENTS: List<String> = listOf(
        "CREATE TABLE IF NOT EXISTS $TABLE (" +
            "$COL_TODO_ID TEXT NOT NULL, " +
            "$COL_DEVICE_ID TEXT NOT NULL, " +
            "$COL_SEQ INTEGER NOT NULL, " +
            "$COL_VECTOR TEXT NOT NULL, " +
            "$COL_PRESENT INTEGER NOT NULL, " +
            "$COL_TITLE TEXT NOT NULL DEFAULT '', " +
            "$COL_START INTEGER NOT NULL DEFAULT 0, " +
            "$COL_DURATION INTEGER NOT NULL DEFAULT 0, " +
            "$COL_NOTE TEXT, " +
            "$COL_REPEAT TEXT NOT NULL DEFAULT 'NONE', " +
            "$COL_KIND TEXT NOT NULL DEFAULT 'bellnote', " +
            "$COL_ALL_DAY INTEGER NOT NULL DEFAULT 0, " +
            "$COL_LOCATION TEXT, " +
            "$COL_RRULE TEXT, " +
            "$COL_DURATION_RAW TEXT, " +
            "$COL_READ_ONLY INTEGER NOT NULL DEFAULT 0, " +
            "$COL_OWNER_DEVICE TEXT NOT NULL DEFAULT '', " +
            "PRIMARY KEY ($COL_TODO_ID, $COL_DEVICE_ID, $COL_SEQ))",
        "CREATE INDEX IF NOT EXISTS idx_sync_versions_device ON $TABLE($COL_DEVICE_ID, $COL_SEQ)",
        "CREATE TABLE IF NOT EXISTS $TABLE_PENDING_CALENDAR ($COL_PENDING_TODO_ID TEXT PRIMARY KEY)",
        "CREATE TABLE IF NOT EXISTS $TABLE_ORPHAN_EVENTS ($COL_ORPHAN_EVENT_ID INTEGER PRIMARY KEY)",
        "CREATE TABLE IF NOT EXISTS $TABLE_CALENDAR_MAP (" +
            "$COL_TODO_ID TEXT PRIMARY KEY, " +
            "$COL_MAP_EVENT_ID INTEGER NOT NULL DEFAULT -1, " +
            "$COL_MAP_CALENDAR_ID INTEGER NOT NULL DEFAULT -1, " +
            "$COL_MAP_ORIGIN_KEY TEXT NOT NULL DEFAULT '', " +
            "$COL_MAP_OWNER_LOCAL INTEGER NOT NULL DEFAULT 0, " +
            "$COL_MAP_READ_ONLY INTEGER NOT NULL DEFAULT 0, " +
            "$COL_MAP_APPLIED_HASH TEXT NOT NULL DEFAULT '')",
        "CREATE INDEX IF NOT EXISTS idx_sync_calendar_map_event ON $TABLE_CALENDAR_MAP($COL_MAP_EVENT_ID)",
        "CREATE TABLE IF NOT EXISTS $TABLE_PENDING_EVENTS ($COL_TODO_ID TEXT PRIMARY KEY)"
    )

    fun apply(db: android.database.sqlite.SQLiteDatabase) {
        for (sql in STATEMENTS) db.execSQL(sql)
        // 旧库的 sync_versions 没有扩展列 → 只加列，不重写既有行（kind 默认 bellnote）。
        val existing = HashSet<String>()
        try {
            db.rawQuery("PRAGMA table_info($TABLE)", null).use { c ->
                val nameIdx = c.getColumnIndex("name")
                if (nameIdx >= 0) while (c.moveToNext()) existing.add(c.getString(nameIdx))
            }
        } catch (e: Exception) {
            // 读不到列信息时直接尝试 ALTER；重复列名会抛，逐个吞掉（下次再试其余）
        }
        for ((col, def) in EXTRA_VERSION_COLUMNS) {
            if (col in existing) continue
            try {
                db.execSQL("ALTER TABLE $TABLE ADD COLUMN $col $def")
            } catch (e: Exception) {
                // 列已存在（并发/系统预热）时忽略
            }
        }
    }
}
