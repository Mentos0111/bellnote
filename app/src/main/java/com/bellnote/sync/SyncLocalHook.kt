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
        // 超长旧字段也能删：墓碑丢掉大备注、截短超长标题（B1）
        val tomb = Tombstone.of(oldContent)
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
        // 新规则：未勾选 = 仅本机，绝不写同步版本；待分配不能写；成员只能改自己创建的（域主/管理者可改任何）。
        val doc = SyncPrefs.spaceDoc(context)
        val meta = doc?.metaOf(todoId)
        if (doc != null) {
            val role = doc.roleOf(deviceId)
            if (role == SyncRole.PENDING) throw SyncWriteRejectedException("pending-role")
            if (meta == null || !meta.policy.enabled) return false
            // 与合并/可见性同一口径：老数据里为空的创建者归域主。
            val creator = doc.creatorOf(todoId)
            if (!SyncAccessRules.canEditEvent(role, deviceId, creator, meta.creatorLeft)) {
                throw SyncWriteRejectedException("no-permission")
            }
            // 老空间里还没定域主（owner 为空）或本机是并列期临时自称的域主时，仍按 legacyClaim 放行；
            // 但真正被降级/不在名单的设备已经在上面的角色判断里被拒。
        }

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

/**
 * B1：本地入口在改系统日历之前调用的预检（与 hook 用同一套 LocalWritePolicy / 校验）。
 * 返回 null = 可以写；否则是拒绝码（conflict-pending / invalid-content / sync-not-ready …）。
 * 调用方应已持有 SyncGate（本对象内部只读版本表，不再加锁）。
 */
object SyncWriteGuard {
    fun forNew(context: Context, content: TodoContent): String? {
        if (!SyncPrefs.isEnabled(context)) return null
        val doc = SyncPrefs.spaceDoc(context)
        if (doc != null) {
            val role = doc.roleOf(SyncPrefs.deviceId(context))
            if (!SyncAccessRules.canCreateEvent(role) || !SyncAccessRules.canViewSpaceContent(role)) return "pending-role"
        }
        return LocalWritePrecheck.create(true, SyncIds.isHexId(SyncPrefs.deviceId(context)), content)
    }

    fun forContent(context: Context, syncId: String, content: TodoContent): String? {
        if (!SyncPrefs.isEnabled(context)) return null
        if (syncId.isBlank()) return forNew(context, content)
        val doc = SyncPrefs.spaceDoc(context)
        val deviceId = SyncPrefs.deviceId(context)
        if (doc != null) {
            val meta = doc.metaOf(syncId)
            if (doc.roleOf(deviceId) == SyncRole.PENDING) return "pending-role"
            if (meta != null && meta.policy.enabled && !SyncVisibility.canEditEvent(doc, syncId, deviceId)) {
                return "no-permission"
            }
        }
        val deviceOk = SyncIds.isHexId(deviceId)
        val store = TodoStore(context)
        val versions = com.bellnote.sync.SyncDb.loadForTodo(store.syncWritableDatabase(), syncId)
        return LocalWritePrecheck.upsert(true, deviceOk, SyncLedger(versions), syncId, content)
    }

    fun forDelete(context: Context, syncId: String, oldContent: TodoContent): String? {
        if (!SyncPrefs.isEnabled(context)) return null
        if (syncId.isBlank()) return null
        val doc = SyncPrefs.spaceDoc(context)
        val deviceId = SyncPrefs.deviceId(context)
        if (doc != null) {
            val meta = doc.metaOf(syncId)
            if (doc.roleOf(deviceId) == SyncRole.PENDING) return "pending-role"
            if (meta != null && meta.policy.enabled && !SyncVisibility.canEditEvent(doc, syncId, deviceId)) {
                return "no-permission"
            }
        }
        val deviceOk = SyncIds.isHexId(deviceId)
        val store = TodoStore(context)
        val versions = SyncDb.loadForTodo(store.syncWritableDatabase(), syncId)
        return LocalWritePrecheck.delete(true, deviceOk, SyncLedger(versions), syncId, oldContent)
    }

    /** 用当前活跃账本行（eventId）做修改预检；没有账本行 → 这次不改账本，允许。 */
    fun forEventUpsert(context: Context, eventId: Long, content: TodoContent): String? {
        if (!SyncPrefs.isEnabled(context)) return null
        val row = TodoStore(context).activeByEventId(eventId) ?: return null
        return forContent(context, row.syncId, content)
    }

    /** 用当前活跃账本行（eventId）做删除预检；没有账本行 → 这次不改账本，允许。 */
    fun forEventDelete(context: Context, eventId: Long): String? {
        if (!SyncPrefs.isEnabled(context)) return null
        val row = TodoStore(context).activeByEventId(eventId) ?: return null
        return forDelete(context, row.syncId, contentOf(row))
    }

    fun forLocalDelete(context: Context, row: com.bellnote.data.LocalTodo): String? =
        forDelete(context, row.syncId, contentOf(row))

    fun contentOf(row: com.bellnote.data.LocalTodo): TodoContent =
        TodoContent(
            row.title, row.startMillis, row.durationMinutes, row.note, row.repeat.name, true,
            allDay = row.allDay
        ).normalized()

    fun contentOf(spec: com.bellnote.data.TodoSpec): TodoContent =
        TodoContent.of(
            spec.title, spec.startMillis, spec.durationMinutes, spec.note, spec.repeat.name, true,
            allDay = spec.allDay
        )

    /** 拒绝码 → 人话（冲突 / 无效数据 / 写表失败 各自说清，B1）。 */
    fun describe(code: String): String = when (code) {
        "conflict-pending" ->
            "这条待办有同步冲突还没选，先去「跨设备同步 → 处理冲突」选一个版本"
        "invalid-content" ->
            "这条待办的数据不符合同步限制（标题最多 ${SyncLimits.MAX_TITLE_CHARS} 字、备注最多 ${SyncLimits.MAX_NOTE_CHARS} 字），这次没有保存"
        "version-write-failed", "version-read-failed" ->
            "同步版本写入失败，这次没有保存（账本已回滚），请重试"
        "sync-not-ready" ->
            "同步还没准备好（缺设备号），请停用后重新新建 / 加入同步空间"
        "no-permission" ->
            "这条事项是别的设备创建的：成员只能改自己创建的事项；需要修改请联系域主或管理者"
        "pending-role" ->
            "已加入空间、等域主分配角色后才能查看和编辑事项"
        else -> SyncEngine.userMessage(code)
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
