package com.bellnote.sync

/**
 * 同步版本表（「同步暂存表」）的表结构。与账本在同一个 SQLite 库里，
 * 这样版本号分配、版本写入能和账本改动放进同一个事务。
 *
 * 停用同步时只清这张表 + 同步配置，绝不动 todos 账本和系统日历。
 */
object SyncSchema {
    const val TABLE = "sync_versions"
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
            "PRIMARY KEY ($COL_TODO_ID, $COL_DEVICE_ID, $COL_SEQ))",
        "CREATE INDEX IF NOT EXISTS idx_sync_versions_device ON $TABLE($COL_DEVICE_ID, $COL_SEQ)"
    )

    fun apply(db: android.database.sqlite.SQLiteDatabase) {
        for (sql in STATEMENTS) db.execSQL(sql)
    }
}
