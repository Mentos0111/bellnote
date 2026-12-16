package com.bellnote.sync

import android.content.ContentValues
import android.content.Context
import com.bellnote.data.CalendarRepository
import com.bellnote.data.LocalTodo
import com.bellnote.data.Prefs
import com.bellnote.data.RepeatRule
import com.bellnote.data.STATUS_ACTIVE
import com.bellnote.data.TodoEvents
import com.bellnote.data.TodoSpec
import com.bellnote.data.TodoStore
import com.bellnote.util.NtfyEndpoint

/**
 * Android 侧的同步协调器：配置、房间引导、导出/导入、冲突选定与实际落库。
 * 合并数学、加解密、文件格式全部在纯 JVM 的 SyncLedger / SyncCrypto / SyncSnapshot / PairCode 里。
 *
 * 本卡不发任何网络请求：只读写本机配置、本机版本表、本机账本、系统日历和 SAF 文件。
 */
class SyncEngine(context: Context) {
    private val app = context.applicationContext
    private val repo = SyncRepository(app)
    private val store = TodoStore(app)
    private val calendars = CalendarRepository(app)

    data class Status(
        val enabled: Boolean,
        val spaceId: String,
        val server: String,
        val versionCount: Int,
        val conflictCount: Int,
        val lastResult: String,
        val lastResultAt: Long
    )

    data class ExportResult(val bytes: ByteArray, val versionCount: Int)

    data class ImportInspection(val incomingCount: Int, val plan: ImportPlan)

    data class ApplyReport(val diff: ImportDiff, val calendarFailures: Int)

    data class MaterializeReport(val added: Int, val changed: Int, val deleted: Int, val calendarFailures: Int)

    fun status(): Status {
        val space = SyncPrefs.space(app)
        val versions = repo.loadVersions()
        val conflicts = SyncLedger(versions).conflicts().size
        return Status(
            enabled = space != null,
            spaceId = space?.spaceId ?: "",
            server = space?.server ?: "",
            versionCount = versions.size,
            conflictCount = conflicts,
            lastResult = SyncPrefs.lastResult(app),
            lastResultAt = SyncPrefs.lastResultAt(app)
        )
    }

    fun conflictOutcomes(): List<TodoOutcome> = SyncLedger(repo.loadVersions()).conflicts()

    fun space(): SyncSpace? = SyncPrefs.space(app)

    fun pairCode(): String? = try {
        SyncPrefs.space(app)?.let { PairCode.encode(it) }
    } catch (e: Exception) {
        null
    }

    /** 现在的收待办 ntfy 主题集合：同步专用主题绝不能和它们撞。 */
    private fun receiveTopics(): Set<String> {
        val out = HashSet<String>()
        try {
            val single = Prefs.ntfyTopic(app)
            if (single.isNotBlank()) out.add(single)
        } catch (e: Exception) {
        }
        try {
            for (t in Prefs.ntfyTopics(app)) if (t.topic.isNotBlank()) out.add(t.topic)
        } catch (e: Exception) {
        }
        return out
    }

    /** 新建同步空间（完全离线）。默认关闭 → 用户点「新建」才会走到这里。 */
    @Synchronized
    fun createSpace(serverInput: String): SyncSpace {
        if (SyncPrefs.isEnabled(app)) throw SyncFormatException("already-enabled")
        val check = NtfyEndpoint.check(serverInput)
        if (!check.ok) throw SyncFormatException("bad-server")
        val space = PairCode.newSpace(check.normalized, receiveTopics())
        repo.clearVersions()
        SyncPrefs.clear(app)
        SyncPrefs.saveNewSpace(app, space, SyncIds.newId())
        bootstrapVersions()
        SyncPrefs.setLastResult(app, "已新建同步空间（离线，未联网）")
        return space
    }

    /** 加入已有同步空间：只导入配对码、写本机配置；同步包靠用户稍后手动导入。 */
    @Synchronized
    fun joinSpace(rawCode: String): SyncSpace {
        if (SyncPrefs.isEnabled(app)) throw SyncFormatException("already-enabled")
        val space = PairCode.decode(rawCode)
        if (space.topic in receiveTopics()) throw SyncFormatException("topic-clash")
        repo.clearVersions()
        SyncPrefs.clear(app)
        SyncPrefs.saveNewSpace(app, space, SyncIds.newId())
        bootstrapVersions()
        SyncPrefs.setLastResult(app, "已加入同步空间（离线，未联网）")
        return space
    }

    /** 停用：只清同步配置、密钥和同步暂存表；账本 todos、系统日历、首页一概不动。 */
    @Synchronized
    fun disable() {
        SyncPrefs.clear(app)
        repo.clearVersions()
    }

    /**
     * 把当前账本里还在的待办，各自生成第一条版本。
     * 新建空间时：这些就是本机账本的全部初始状态。
     * 加入空间时：先作为本机自己的分支；第一次导入时再按「标题 + 开始时间」精确口径认到对方的编号下。
     */
    private fun bootstrapVersions() {
        val deviceId = SyncPrefs.deviceId(app)
        if (!SyncIds.isHexId(deviceId)) return
        val db = repo.database()
        val rows = store.all()
        db.beginTransaction()
        try {
            for (row in rows) {
                var syncId = row.syncId
                if (syncId.isBlank()) {
                    syncId = SyncIds.newId()
                    db.update(
                        "todos",
                        ContentValues().apply { put("sync_id", syncId) },
                        "id = ?", arrayOf(row.id.toString())
                    )
                }
                if (SyncDb.loadForTodo(db, syncId).isNotEmpty()) continue
                val content = TodoContent(
                    row.title, row.startMillis, row.durationMinutes, row.note, row.repeat.name, true
                ).normalized()
                if (SyncValidate.content(content) != null) continue
                var seq = SyncPrefs.allocateSeq(app)
                val floor = SyncDb.maxDeviceSeq(db, deviceId)
                while (seq <= floor) seq = SyncPrefs.allocateSeq(app)
                SyncDb.insert(
                    db,
                    SyncVersion(syncId, deviceId, seq, mapOf(deviceId to seq), content)
                )
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    /** 导出：全部版本 → 规范快照 → 压缩 → AES-256-GCM 加密。 */
    fun exportPackage(): ExportResult {
        val space = SyncPrefs.space(app) ?: throw SyncFormatException("not-enabled")
        val versions = repo.loadVersions()
        val snapshot = SyncSnapshot.encode(versions)
        val encrypted = SyncCrypto.encrypt(snapshot, space.keyBytes())
        SyncPrefs.setLastResult(app, "已导出同步包：${versions.size} 个版本，${encrypted.size} 字节")
        return ExportResult(encrypted, versions.size)
    }

    /** 只读检查一个同步包并算出预览；任何校验失败都在这里抛错，不碰账本。 */
    fun inspectImport(packageBytes: ByteArray): ImportInspection {
        val space = SyncPrefs.space(app) ?: throw SyncFormatException("not-enabled")
        val snapshot = SyncCrypto.decrypt(packageBytes, space.keyBytes())
        val incoming = SyncSnapshot.decode(snapshot)
        val localVersions = repo.loadVersions()
        val active = LinkedHashMap<String, TodoContent>()
        for (row in store.all()) {
            if (row.syncId.isBlank()) continue
            if (!active.containsKey(row.syncId)) {
                active[row.syncId] = TodoContent(
                    row.title, row.startMillis, row.durationMinutes, row.note, row.repeat.name, true
                ).normalized()
            }
        }
        val plan = ImportPlanner.plan(
            localVersions, active.entries.map { it.key to it.value }, incoming,
            SyncPrefs.deviceId(app)
        )
        return ImportInspection(incoming.size, plan)
    }

    /** 用户确认后才调：版本表 + rekey 在一个 SQLite 事务里换掉，再按合并结论写账本和日历。 */
    fun applyImport(inspection: ImportInspection): ApplyReport {
        val plan = inspection.plan
        val db = repo.database()
        db.beginTransaction()
        try {
            for ((from, to) in plan.rekeys) repo.relinkLedger(db, from, to)
            SyncDb.replaceAll(db, plan.mergedVersions)
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
        val report = materializeOutcomes(plan.outcomes)
        val text = "导入：新增 ${report.added} / 修改 ${report.changed} / 删除 ${report.deleted} / 冲突 ${plan.diff.conflicts}"
        SyncPrefs.setLastResult(app, text)
        return ApplyReport(plan.diff.copy(added = report.added, changed = report.changed, deleted = report.deleted),
            report.calendarFailures)
    }

    /** 把账本重新对齐到版本表的合并结论（幂等；打开同步页时顺手补一次，防中途被打断）。 */
    fun materializeAll(): MaterializeReport = materializeOutcomes(SyncLedger(repo.loadVersions()).outcomes())

    /** 用户选定了某个 head：生成覆盖所有旧分支的新版本 → 写回账本与日历。 */
    @Synchronized
    fun resolveConflict(todoId: String, chosenKey: String): Boolean {
        val deviceId = SyncPrefs.deviceId(app)
        if (!SyncIds.isHexId(deviceId)) return false
        val versions = repo.loadVersions()
        val ledger = SyncLedger(versions)
        val outcome = ledger.outcome(todoId)
        if (!outcome.conflict) return false
        val floor = versions.filter { it.deviceId == deviceId }.maxOfOrNull { it.seq } ?: 0L
        var seq = SyncPrefs.allocateSeq(app)
        while (seq <= floor) seq = SyncPrefs.allocateSeq(app)
        ledger.resolve(todoId, chosenKey, deviceId, seq)
        repo.replaceVersions(ledger.all())
        materializeOutcomes(listOf(ledger.outcome(todoId)))
        SyncPrefs.setLastResult(app, "已选定冲突版本，并生成覆盖所有旧分支的新版本")
        return true
    }

    /**
     * 按合并结论改本机账本 + 系统日历。
     * 内容不变就不动（保证重复导入 / 重开页面不重复写日历）。
     * 没日历权限时：账本照写，日历这步失败只计数降级，不崩；授权后定时对账会补齐。
     */
    private fun materializeOutcomes(outcomes: List<TodoOutcome>): MaterializeReport {
        var added = 0
        var changed = 0
        var deleted = 0
        var calendarFailures = 0
        val activeBySync = HashMap<String, LocalTodo>()
        for (row in store.all()) {
            if (row.syncId.isNotBlank()) activeBySync.putIfAbsent(row.syncId, row)
        }
        for (o in outcomes) {
            val desired = o.content?.normalized()
            val row = activeBySync[o.todoId] ?: store.findBySyncId(o.todoId)
            if (desired != null && desired.present) {
                val current = row?.takeIf { it.status == STATUS_ACTIVE }?.let {
                    TodoContent(it.title, it.startMillis, it.durationMinutes, it.note, it.repeat.name, true).normalized()
                }
                if (current != null && current == desired) continue
                val spec = TodoSpec(
                    title = desired.title,
                    startMillis = desired.startMillis,
                    durationMinutes = desired.durationMinutes,
                    note = desired.note,
                    repeat = RepeatRule.values().firstOrNull { it.name == desired.repeat } ?: RepeatRule.NONE
                )
                var eventId = -1L
                try {
                    val calendarId = calendars.defaultCalendarId()
                    eventId = if (row != null && row.status == STATUS_ACTIVE && row.eventId > 0) {
                        val ok = calendars.updateEvent(row.eventId, spec, calendarId)
                        if (ok) row.eventId else calendars.insertEvent(spec, calendarId)
                    } else {
                        calendars.insertEvent(spec, calendarId)
                    }
                } catch (e: Exception) {
                    eventId = -1L
                }
                if (eventId <= 0) calendarFailures++
                store.applyRemoteUpsert(o.todoId, spec, eventId)
                if (row != null && row.status == STATUS_ACTIVE) changed++ else added++
                TodoEvents.notifyChanged("sync")
            } else {
                if (row == null || row.status != STATUS_ACTIVE) continue
                try {
                    if (row.eventId > 0) calendars.deleteEvent(row.eventId)
                } catch (e: Exception) {
                    calendarFailures++
                }
                store.applyRemoteDelete(o.todoId)
                deleted++
                TodoEvents.notifyChanged("sync")
            }
        }
        return MaterializeReport(added, changed, deleted, calendarFailures)
    }

    companion object {
        /** 设置页那一行状态摘要（给 SettingsActivity 用）。 */
        fun summaryText(context: Context): String {
            val space = SyncPrefs.space(context)
            if (space == null) {
                return "未开启（默认关闭）。只同步 Bellnote 自己的待办账本；不会同步日历账号、设置、AI Key、ntfy 收件设置和日志。"
            }
            val versions = SyncRepository(context).loadVersions()
            val conflicts = SyncLedger(versions).conflicts().size
            val lines = StringBuilder("已开启 · 只在本机保存配置，本版不联网（离线包手动导入导出）")
            if (conflicts > 0) lines.append("\n冲突待处理 $conflicts 条，点开去选")
            return lines.toString()
        }

        /** 把错误 code 翻成人话（不带任何正文/钥匙）。 */
        fun userMessage(code: String): String = when (code) {
            "bad-magic", "bad-version", "bad-header", "bad-length" ->
                "这不是这个版本的 Bellnote 能识别的同步包（魔数/版本不对）"
            "bad-key-or-tampered", "decrypt-failed" ->
                "打不开：钥匙不对，或者同步包被改过 / 坏了"
            "truncated" -> "文件不完整（被截断了）"
            "too-large", "too-many-versions" -> "文件太大了，超出允许的大小上限"
            "corrupt-compressed" -> "同步包内容坏了（解压失败）"
            "trailing-bytes", "bad-order" -> "同步包数据乱序或有重复，已拒绝"
            "bad-title", "bad-start", "bad-duration", "bad-note", "bad-repeat", "bad-tombstone",
            "bad-content", "bad-string", "bad-count", "bad-boolean", "bad-vector", "bad-seq",
            "bad-todo-id", "bad-device-id", "duplicate-version", "version-collision", "empty-snapshot" ->
                "同步包里的待办数据不合法，已拒绝（没有改动本机数据）"
            "bad-pair-code" -> "配对码不对（抄错或少了字符）"
            "bad-server" -> "服务器地址不对：公网必须 https，只有家里/本机局域网地址才允许 http"
            "bad-topic", "topic-clash" -> "这个同步主题不能用（或和现有收待办主题撞了）"
            "bad-key", "bad-nonce" -> "钥匙格式不对"
            "bad-space" -> "空间号不对"
            "already-enabled" -> "这个手机已经开启同步了，先停用再换新空间"
            "not-enabled" -> "同步还没开启"
            else -> "同步包验证失败（$code），没有改动本机数据"
        }
    }
}
