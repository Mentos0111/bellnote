package com.bellnote.sync

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.util.Log
import com.bellnote.data.CalendarRepository
import com.bellnote.data.CalendarWriteRules
import com.bellnote.data.LocalTodo
import com.bellnote.data.Prefs
import com.bellnote.data.RepeatRule
import com.bellnote.data.SOURCE_SYNC
import com.bellnote.data.STATUS_ACTIVE
import com.bellnote.data.STATUS_DELETED
import com.bellnote.data.TodoEvents
import com.bellnote.data.TodoSpec
import com.bellnote.data.TodoStore
import com.bellnote.util.NtfyEndpoint

/**
 * Android 侧的同步协调器：配置、空间引导、导出/导入、冲突选定与实际落库。
 * 合并数学、加解密、文件格式全部在纯 JVM 的 SyncLedger / SyncCrypto / SyncSnapshot / PairCode 里。
 *
 * 本类负责配置、版本合并、离线包/冲突与落账；联网收发在 [syncNow] 里走独立的专用 ntfy 主题。
 *
 * 结构（返工后）：
 *  - 所有入口都在 [SyncGate] 里（与 TodoStore 本地写同一把可重入门闩）；
 *  - 版本表 / rekey / todos 行改在同一个 SQLite 事务里提交（H4）；
 *  - 系统日历的写在外面做：失败的待办进 `sync_pending_calendar` 队列，启动 / 对账 / 再次导入时重试（H4/M3）；
 *  - 预览只记包 + 摘要；确认时重读本机状态重算，摘要不一致拒绝 preview-stale（H2）。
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
        val lastResultAt: Long,
        val skippedBootstrap: Int = 0,
        val pendingCalendar: Int = 0,
        val lastNetSuccessAt: Long = 0L,
        val lastNetError: String = "",
        val lastNetSummary: String = "",
        val lastNetErrorAt: Long = 0L,
        val scope: SyncScope = SyncScope.BELLNOTE,
        val skippedSystemEvents: Int = 0,
        val pendingSystemEvents: Int = 0,
        val calendarUnavailable: Boolean = false,
        val spaceName: String = "",
        val role: SyncRole = SyncRole.PENDING,
        val myDeviceId: String = "",
        val myDeviceName: String = "",
        val devices: List<SpaceDevice> = emptyList(),
        val leftDevices: Set<String> = emptySet(),
        val epoch: Int = 0,
        val legacyClaim: Boolean = false
    )

    /** 一次联网同步的结果（计数用于 UI/toast；不含正文）。 */
    data class NetSyncResult(
        val ok: Boolean,
        val added: Int = 0,
        val changed: Int = 0,
        val deleted: Int = 0,
        val conflicts: Int = 0,
        val received: Int = 0,
        val sent: Int = 0,
        val error: String? = null,
        /** 按最新角色表被拒绝的越权版本数（B1；界面显示）。 */
        val rejectedUnauthorized: Int = 0
    )

    data class ExportResult(val bytes: ByteArray, val versionCount: Int)

    /** 预览结果：只保留原始包 + 当时算出的计划（含状态摘要 fingerprint）+ 合并后的空间文档。 */
    data class ImportInspection(
        val bytes: ByteArray,
        val plan: ImportPlan,
        val doc: SpaceDoc? = null,
        val rejectedUnauthorized: Int = 0
    )

    data class ApplyReport(val diff: ImportDiff, val calendarFailures: Int, val rejectedUnauthorized: Int = 0)

    data class MaterializeReport(
        val added: Int,
        val changed: Int,
        val deleted: Int,
        val calendarFailures: Int
    )

    fun status(): Status = SyncGate.withLock {
        ensureMigratedLocked()
        val space = SyncPrefs.space(app)
        val doc = SyncPrefs.spaceDoc(app)
        val deviceId = SyncPrefs.deviceId(app)
        val versions = repo.loadVersions()
        val role = doc?.roleOf(deviceId) ?: SyncRole.PENDING
        val pending = space != null && role == SyncRole.PENDING
        val visibleVersions = if (pending) emptyList() else SyncVisibility.filterLocalVersions(doc, versions, deviceId)
        val conflicts = SyncLedger(visibleVersions).conflicts().size
        Status(
            enabled = space != null,
            spaceId = space?.spaceId ?: "",
            server = space?.server ?: "",
            versionCount = visibleVersions.size,
            conflictCount = conflicts,
            lastResult = SyncPrefs.lastResult(app),
            lastResultAt = SyncPrefs.lastResultAt(app),
            skippedBootstrap = SyncPrefs.bootstrapSkipped(app),
            pendingCalendar = SyncDb.pendingIds(repo.database()).size,
            lastNetSuccessAt = SyncPrefs.lastNetSuccessAt(app),
            lastNetError = SyncPrefs.lastNetError(app),
            lastNetSummary = SyncPrefs.lastNetSummary(app),
            lastNetErrorAt = SyncPrefs.lastNetErrorAt(app),
            scope = SyncPrefs.scope(app),
            skippedSystemEvents = SyncPrefs.skippedSystemEvents(app),
            pendingSystemEvents = SyncDb.pendingEventIds(repo.database()).size,
            calendarUnavailable = SyncPrefs.calendarUnavailable(app),
            // B6：待分配设备什么都不暴露：空间名 / 设备列表 / 退出设备一律清空。
            spaceName = SyncStatusPrivacy.spaceName(doc, deviceId),
            role = role,
            myDeviceId = deviceId,
            myDeviceName = SyncPrefs.deviceName(app),
            devices = SyncStatusPrivacy.devices(doc, deviceId),
            leftDevices = SyncStatusPrivacy.leftDevices(doc, deviceId),
            epoch = if (pending) 0 else (doc?.epoch ?: space?.epoch ?: 0),
            legacyClaim = if (pending) false else (doc?.legacyClaim ?: false)
        )
    }

    /** 旧数据迁移（老空间无空间文档）：老已同步事项自动已勾选、名单全部设备；老空间叫「我的空间」。幂等。 */
    private fun ensureMigratedLocked() {
        val space = SyncPrefs.space(app) ?: return
        val deviceId = SyncPrefs.deviceId(app)
        if (!SyncIds.isHexId(deviceId)) return
        if (SyncPrefs.spaceDoc(app) != null) return
        val now = System.currentTimeMillis()
        val name = SyncPrefs.deviceName(app).ifBlank { "我的设备" }
        var doc = SpaceDocMerge.legacySeed(deviceId, name, now)
        val versionIds = try {
            repo.loadVersions().map { it.todoId }.toSet()
        } catch (e: Exception) {
            emptySet()
        }
        doc = SpaceDocMerge.legacyAutoCheck(doc, versionIds)
        // 老空间要是当初选了 all_calendar，保持原范围（旧配对码兼容）；空间名/域主按新规则补上。
        if (doc.name.isBlank()) doc = doc.copy(name = SyncSpaceName.DEFAULT_OLD_SPACE)
        SyncPrefs.saveSpaceDoc(app, doc)
        // 老空间的对象存储字段里有 pair code 旧 meta；同步补存，不影响旧行为。
        try {
            val old = SyncPrefs.space(app)
            if (old != null && !old.hasV3Meta()) {
                val updated = old.copy(
                    spaceName = doc.name, ownerDevice = doc.ownerDevice, epoch = doc.epoch, revision = doc.revision
                )
                // 只更新 meta 字段，保留游标/摘要（不触发重发）
                SyncPrefs.updateSpaceMeta(app, updated.spaceName, updated.ownerDevice, updated.epoch, updated.revision)
            }
        } catch (e: Exception) {
        }
    }

    /** 供界面在编辑页/同步页打开前确保旧数据已迁移。 */
    fun ensureMigrated() = SyncGate.withLock { ensureMigratedLocked() }

    fun spaceDoc(): SpaceDoc? = SyncGate.withLock {
        ensureMigratedLocked()
        SyncPrefs.spaceDoc(app)
    }

    fun conflictOutcomes(): List<TodoOutcome> = SyncGate.withLock {
        ensureMigratedLocked()
        val doc = SyncPrefs.spaceDoc(app)
        val deviceId = SyncPrefs.deviceId(app)
        // B4：只有本机当前可见的版本才能出现在冲突页；被隐藏的事项不泄露、不显示。
        SyncLedger(SyncVisibility.filterLocalVersions(doc, repo.loadVersions(), deviceId)).conflicts()
    }

    fun space(): SyncSpace? = SyncPrefs.space(app)

    fun pairCode(): String? = try {
        SyncGate.withLock {
            ensureMigratedLocked()
            val space = SyncPrefs.space(app)
            val doc = SyncPrefs.spaceDoc(app)
            // 待分配不能生成配对码；已分配到角色的任何设备都可以邀请。
            if (space != null && doc != null && !SyncAccessRules.canInvite(doc.roleOf(SyncPrefs.deviceId(app)))) {
                return@withLock null
            }
            if (space == null) null else {
                val full = space.copy(
                    spaceName = doc?.name ?: space.spaceName ?: SyncSpaceName.DEFAULT_OLD_SPACE,
                    ownerDevice = doc?.ownerDevice ?: space.ownerDevice,
                    epoch = doc?.epoch ?: space.epoch,
                    revision = doc?.revision ?: space.revision
                )
                PairCode.encode(full)
            }
        }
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
    fun createSpace(
        serverInput: String,
        scope: SyncScope = SyncScope.BELLNOTE,
        spaceName: String = SyncSpaceName.DEFAULT_OLD_SPACE
    ): SyncSpace = SyncGate.withLock {
        if (SyncPrefs.isEnabled(app)) throw SyncFormatException("already-enabled")
        val check = NtfyEndpoint.check(serverInput)
        if (!check.ok) throw SyncFormatException("bad-server")
        val validName = SyncSpaceName.valid(spaceName) ?: throw SyncFormatException("bad-space-name")
        val deviceId = SyncIds.newId()
        val space = PairCode.newSpace(
            check.normalized, receiveTopics(), scope = scope, spaceName = validName, ownerDevice = deviceId, epoch = 0
        )
        val keepName = SyncPrefs.deviceName(app)
        clearStagingLocked()
        SyncPrefs.clear(app)
        SyncPrefs.saveNewSpace(app, space, deviceId)
        val rawDeviceName = keepName.ifBlank { "我的设备" }
        val deviceName = SyncDeviceName.valid(rawDeviceName) ?: "我的设备"
        SyncPrefs.setDeviceName(app, deviceName)
        val doc = SpaceDoc(
            name = validName,
            ownerDevice = deviceId,
            epoch = 0,
            legacyClaim = false,
            devices = listOf(SpaceDevice(deviceId, deviceName, SyncRole.OWNER, viaLegacy = false, allDaySync = true))
        )
        SyncPrefs.saveSpaceDoc(app, doc)
        // 新空间：每条事项默认不勾 → bootstrap 不生成任何同步版本（只补 sync_id 本地编号）。
        bootstrapVersions()
        if (scope == SyncScope.ALL_CALENDAR) {
            // 新方式：系统日历事项也只是建本地映射，默认不勾、不生成版本；勾选后才纳入。
            captureCalendarLocked()
        }
        refreshSummaryCacheLocked()
        SyncPrefs.setLastResult(app, "已新建同步空间「$validName」")
        SyncAutoSync.request(app)
        space
    }

    private fun clearStagingLocked() {
        val db = repo.database()
        db.beginTransaction()
        try {
            SyncDb.clear(db)
            SyncDb.clearPending(db)
            SyncDb.clearOrphans(db)
            SyncDb.clearCalendarMaps(db)
            SyncDb.clearPendingEvents(db)
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    /** 加入已有同步空间：只导入配对码、写本机配置；同步包靠用户稍后手动导入。范围跟随配对码。 */
    @Synchronized
    fun joinSpace(rawCode: String): SyncSpace = SyncGate.withLock {
        if (SyncPrefs.isEnabled(app)) throw SyncFormatException("already-enabled")
        val space = PairCode.decode(rawCode)
        if (space.topic in receiveTopics()) throw SyncFormatException("topic-clash")
        val keepName = SyncPrefs.deviceName(app).ifBlank { "我的设备" }
        val deviceId = SyncIds.newId()
        val deviceName = SyncDeviceName.valid(keepName) ?: "我的设备"
        clearStagingLocked()
        SyncPrefs.clear(app)
        SyncPrefs.saveNewSpace(app, space, deviceId)
        SyncPrefs.setDeviceName(app, deviceName)
        // 新加入先「待分配」。v3 新码带空间名/域主；旧码（v1/v2）显示「未命名空间」并当老设备（先成员）。
        val legacyCode = !space.hasV3Meta()
        val displayName = if (space.spaceName != null) space.spaceName!! else SyncSpaceName.UNNAMED_LEGACY_JOIN
        val doc = SpaceDoc(
            name = displayName,
            ownerDevice = space.ownerDevice,
            epoch = space.epoch,
            legacyClaim = legacyCode,
            devices = listOf(
                // B8：新码加入先「待分配」；用 v1/v2 旧配对码进来的老设备直接先当成员（规则 G），
                // 否则旧域主只会发无空间文档的旧快照时，它永远是待分配、一个事项都收不到。
                SpaceDevice(
                    deviceId, deviceName,
                    if (legacyCode) SyncRole.MEMBER else SyncRole.PENDING,
                    viaLegacy = legacyCode,
                    allDaySync = true
                )
            ),
            revision = space.revision
        )
        SyncPrefs.saveSpaceDoc(app, doc)
        // 加入时本机已有事项全部默认不勾（从零开始勾）；只有旧快照导入时才按老数据迁移。
        bootstrapVersions()
        if (space.scope == SyncScope.ALL_CALENDAR) captureCalendarLocked()
        refreshSummaryCacheLocked()
        SyncPrefs.setLastResult(
            app,
            if (legacyCode) "已用旧配对码加入同步空间「$displayName」（老设备先当成员）"
            else "已加入同步空间「$displayName」（待分配）"
        )
        SyncAutoSync.request(app)
        space
    }

    /** 编辑页用：把某个 eventId 对应的同步事项号找出来（Bellnote 账本行或系统日历映射）。 */
    fun eventSyncId(eventId: Long): String? = SyncGate.withLock {
        ensureMigratedLocked()
        if (SyncPrefs.space(app) != null && SyncPrefs.scope(app) == SyncScope.ALL_CALENDAR) {
            try {
                captureCalendarLocked()
            } catch (e: Exception) {
            }
        }
        val fromLedger = store.activeByEventId(eventId)?.syncId?.takeIf { it.isNotBlank() }
        if (fromLedger != null) return@withLock fromLedger
        try {
            SyncDb.loadCalendarMaps(repo.database()).firstOrNull { it.eventId == eventId }?.todoId
        } catch (e: Exception) {
            null
        }
    }

    /** 一条事项的同步设置 + 当前设备/角色（编辑页勾选框用）。 */
    data class EventPolicyInfo(
        val todoId: String,
        val enabled: Boolean,
        val targets: Set<String>?,
        val creatorDevice: String,
        val isCreator: Boolean,
        val role: SyncRole,
        val canEdit: Boolean,
        val canDeleteEverywhere: Boolean,
        val canManageTargets: Boolean,
        val creatorLeft: Boolean,
        val devices: List<SpaceDevice>,
        val myDeviceId: String,
        val spaceName: String
    )

    fun eventPolicyInfo(todoId: String): EventPolicyInfo? = SyncGate.withLock {
        if (SyncPrefs.space(app) == null || todoId.isBlank()) return@withLock null
        ensureMigratedLocked()
        val doc = SyncPrefs.spaceDoc(app) ?: return@withLock null
        val deviceId = SyncPrefs.deviceId(app)
        val meta = doc.metaOf(todoId)
        // 没元数据 = 从未同步过的本机事项，创建者就是本机；有元数据则用统一口径（空创建者归域主）。
        val creator = if (meta == null) deviceId else doc.creatorOf(todoId)
        val role = doc.roleOf(deviceId)
        EventPolicyInfo(
            todoId = todoId,
            enabled = meta?.policy?.enabled == true,
            targets = meta?.policy?.targets,
            creatorDevice = creator,
            isCreator = creator == deviceId,
            role = role,
            canEdit = SyncVisibility.canEditEvent(doc, todoId, deviceId),
            canDeleteEverywhere = SyncVisibility.canDeleteEverywhere(doc, todoId, deviceId),
            canManageTargets = SyncAccessRules.canEditEvent(role, deviceId, creator, meta?.creatorLeft == true),
            creatorLeft = meta?.creatorLeft == true,
            devices = if (role == SyncRole.PENDING) emptyList()
            else doc.devices.filter { it.role != SyncRole.PENDING && it.deviceId != creator && it.deviceId !in doc.leftDevices },
            myDeviceId = deviceId,
            spaceName = if (role == SyncRole.PENDING) "" else doc.name
        )
    }

    /**
     * 改某条事项的同步设置（勾选 / 取消勾选 / 发给谁）。权限：域主/管理者可改任何，成员只能改自己创建的，
     * 待分配不能改。取消勾选：不写新版本、不动本机原件，只是下一次发布的快照不再包含它 → 别人的副本被删。
     * 勾上：若还没有版本，用本机当前内容补一条（别人才会收到）。
     */
    fun setEventPolicy(todoId: String, policy: EventSyncPolicy): Boolean = SyncGate.withLock<Boolean> {
        SyncPrefs.space(app) ?: throw SyncFormatException("not-enabled")
        ensureMigratedLocked()
        val deviceId = SyncPrefs.deviceId(app)
        val doc = SyncPrefs.spaceDoc(app) ?: throw SyncFormatException("not-enabled")
        val role = doc.roleOf(deviceId)
        if (role == SyncRole.PENDING) throw SyncFormatException("pending-role")
        val meta = doc.metaOf(todoId)
        val creator = if (meta == null) deviceId else doc.creatorOf(todoId)
        if (!SyncVisibility.canEditEvent(doc, todoId, deviceId)) throw SyncFormatException("no-permission")
        val allowed = doc.assignedDevices() + creator + deviceId
        val cleanedTargets = policy.targets?.filter { it in allowed }?.toSet()
        val cleaned = EventSyncPolicy(enabled = policy.enabled, targets = if (policy.enabled) cleanedTargets else null)
        val nextDoc = SpaceDocMerge.withEventPolicy(doc, todoId, creator, cleaned, deviceId)

        // B5：先把「勾选」写进文档是为了让底层写版本的门禁放行；但任何一步失败都必须回滚文档、抛错，
        // 绝不能显示已勾选却没有同步版本（写一半）。
        SyncPrefs.saveSpaceDoc(app, nextDoc)
        var wrote = false
        var failure: String? = null
        if (cleaned.enabled) {
            val db = repo.database()
            try {
                val row = store.findBySyncId(todoId)?.takeIf { it.status == STATUS_ACTIVE }
                if (row != null) {
                    wrote = SyncLocalHook.onUpsert(app, db, todoId, contentOf(row))
                } else {
                    val map = SyncDb.loadCalendarMaps(db).firstOrNull { it.todoId == todoId }
                    val head = outcomeOfLocked(db, todoId)?.content
                    var content: TodoContent? = head?.takeIf { it.present }
                    if (content == null && map != null && map.eventId > 0) {
                        try {
                            val lk = calendars.lookupExternalEvent(map.eventId)
                            if (lk is CalendarRepository.EventLookup.Found) {
                                content = CalendarScope.toContent(lk.event, deviceId)
                            }
                        } catch (e: Exception) {
                        }
                    }
                    if (content != null) wrote = emitCalendarIfChangedLocked(db, todoId, content)
                    else failure = "invalid-content"
                }
                // 写完后必须真的存在一条「存在」的可见 head，且不在冲突里；否则算失败。
                val outcome = outcomeOfLocked(db, todoId)
                if (failure == null) {
                    when {
                        outcome == null || outcome.heads.isEmpty() -> failure = "version-write-failed"
                        outcome.conflict -> failure = "conflict-pending"
                        outcome.content == null -> failure = "invalid-content"
                    }
                }
            } catch (e: SyncWriteRejectedException) {
                failure = e.code
            } catch (e: Exception) {
                Log.w(TAG, "写同步版本失败：${e.javaClass.simpleName}")
                failure = "version-write-failed"
            }
        }
        if (failure != null) {
            // 回滚文档（rev 不前进）；调用方收到异常后界面必须仍显示未勾选。
            SyncPrefs.saveSpaceDoc(app, doc)
            throw SyncWriteRejectedException(failure)
        }
        // 本机被调出自己不是创建者的事项名单 → 立即删本机同步副本 + 隐藏版本（不动自己记的原件）。
        if (!SyncVisibility.localVisible(nextDoc, todoId, deviceId) && creator != deviceId) {
            val db = repo.database()
            db.beginTransaction()
            try {
                cleanupInvisibleLocked(db, setOf(todoId))
                SyncDb.replaceAll(db, SyncDb.loadAll(db).filterNot { it.todoId == todoId })
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
        }
        refreshSummaryCacheLocked()
        SyncPrefs.setLastResult(app, if (cleaned.enabled) "已勾选同步：$todoId" else "已取消同步勾选（本机保留）")
        SyncAutoSync.request(app)
        wrote
    }

    /** 域主改空间名（1～20 字）。 */
    @Synchronized
    fun renameSpace(rawName: String): Boolean = SyncGate.withLock<Boolean> {
        val space = SyncPrefs.space(app) ?: throw SyncFormatException("not-enabled")
        ensureMigratedLocked()
        val doc = SyncPrefs.spaceDoc(app) ?: return@withLock false
        val valid = SyncSpaceName.valid(rawName) ?: throw SyncFormatException("bad-space-name")
        val next = SpaceDocMerge.rename(doc, SyncPrefs.deviceId(app), valid)
            ?: throw SyncFormatException("not-owner")
        SyncPrefs.saveSpaceDoc(app, next)
        SyncPrefs.updateSpaceMeta(app, next.name, next.ownerDevice, next.epoch, next.revision)
        SyncPrefs.setLastResult(app, "已改空间名为「${next.name}」")
        SyncAutoSync.request(app)
        true
    }

    /** 本机改名（同步到别的设备）。 */
    @Synchronized
    fun renameDevice(rawName: String): Boolean = SyncGate.withLock<Boolean> {
        SyncPrefs.space(app) ?: throw SyncFormatException("not-enabled")
        ensureMigratedLocked()
        val doc = SyncPrefs.spaceDoc(app) ?: return@withLock false
        val valid = SyncDeviceName.valid(rawName) ?: throw SyncFormatException("bad-device-name")
        val next = SpaceDocMerge.renameDevice(doc, SyncPrefs.deviceId(app), valid)
            ?: throw SyncFormatException("bad-device-name")
        SyncPrefs.saveSpaceDoc(app, next)
        SyncPrefs.setDeviceName(app, valid)
        SyncAutoSync.request(app)
        true
    }

    /** 域主改任意设备（含成员）的显示名；只改显示名，不改那串设备号。 */
    @Synchronized
    fun renameDeviceByOwner(targetDeviceId: String, rawName: String): Boolean = SyncGate.withLock<Boolean> {
        SyncPrefs.space(app) ?: throw SyncFormatException("not-enabled")
        ensureMigratedLocked()
        val doc = SyncPrefs.spaceDoc(app) ?: return@withLock false
        val actor = SyncPrefs.deviceId(app)
        if (actor != doc.ownerDevice) throw SyncFormatException("not-owner")
        val valid = SyncDeviceName.valid(rawName) ?: throw SyncFormatException("bad-device-name")
        val next = SpaceDocMerge.renameDeviceByOwner(doc, actor, targetDeviceId, valid)
            ?: throw SyncFormatException("bad-device")
        SyncPrefs.saveSpaceDoc(app, next)
        if (targetDeviceId == actor) SyncPrefs.setDeviceName(app, valid)
        SyncPrefs.setLastResult(app, "已改设备显示名")
        SyncAutoSync.request(app)
        true
    }

    /** 域主分配 / 升降角色（不能直接造第二个域主；转让走 transferOwner）。 */
    @Synchronized
    fun assignRole(deviceId: String, role: SyncRole): Boolean = SyncGate.withLock<Boolean> {
        SyncPrefs.space(app) ?: throw SyncFormatException("not-enabled")
        ensureMigratedLocked()
        val doc = SyncPrefs.spaceDoc(app) ?: return@withLock false
        val maxSeq = repo.loadVersions().filter { it.deviceId == deviceId }.maxOfOrNull { it.seq } ?: 0L
        val next = SpaceDocMerge.assignRole(doc, SyncPrefs.deviceId(app), deviceId, role, maxSeqForDevice = maxSeq)
            ?: throw SyncFormatException(if (role == SyncRole.OWNER) "use-transfer" else "not-owner")
        SyncPrefs.saveSpaceDoc(app, next)
        SyncPrefs.setLastResult(app, "已更新设备角色")
        SyncAutoSync.request(app)
        true
    }

    /** 域主转让：新域主必须是已分配角色的设备；原域主变管理者。 */
    @Synchronized
    fun transferOwner(newOwnerDevice: String): Boolean = SyncGate.withLock<Boolean> {
        SyncPrefs.space(app) ?: throw SyncFormatException("not-enabled")
        ensureMigratedLocked()
        val doc = SyncPrefs.spaceDoc(app) ?: return@withLock false
        val next = SpaceDocMerge.transferOwner(doc, SyncPrefs.deviceId(app), newOwnerDevice)
            ?: throw SyncFormatException("transfer-failed")
        SyncPrefs.saveSpaceDoc(app, next)
        SyncPrefs.updateSpaceMeta(app, next.name, next.ownerDevice, next.epoch, next.revision)
        SyncPrefs.setLastResult(app, "已转让域主；原域主现在是管理者")
        SyncAutoSync.request(app)
        true
    }

    /**
     * 域主移出设备：真吊销 —— 立刻换新钥匙 + 新中转主题 + 新配对码（epoch+1）；设备名单移除它，
     * 它创建的事项标为创建者已离场（域主/管理者可彻底删除）；本机数据（双方）都不删。
     * 其余设备必须用新配对码重新加入（保留本机数据）。旧码/旧钥匙解不开新内容。
     */
    @Synchronized
    fun removeDevice(targetDeviceId: String): Boolean = SyncGate.withLock<Boolean> {
        val space = SyncPrefs.space(app) ?: throw SyncFormatException("not-enabled")
        ensureMigratedLocked()
        val doc = SyncPrefs.spaceDoc(app) ?: return@withLock false
        val actor = SyncPrefs.deviceId(app)
        if (actor != doc.ownerDevice) throw SyncFormatException("not-owner")
        if (targetDeviceId == actor) throw SyncFormatException("must-transfer")
        val maxSeq = repo.loadVersions().filter { it.deviceId == targetDeviceId }.maxOfOrNull { it.seq } ?: 0L
        val next = SpaceDocMerge.rotate(doc, actor, setOf(targetDeviceId), mapOf(targetDeviceId to maxSeq))
            ?: throw SyncFormatException("bad-device")
        applyRotationLocked(space, next)
        SyncPrefs.setLastResult(app, "已移出设备并换锁：旧配对码已作废，请把新配对码当面给其余设备重新加入")
        true
    }

    /** 有设备主动退出后，域主确认换锁（移除已退出的设备，重新生成钥匙/主题/配对码）。 */
    @Synchronized
    fun rotateForLeftDevices(): Int = SyncGate.withLock<Int> {
        val space = SyncPrefs.space(app) ?: throw SyncFormatException("not-enabled")
        ensureMigratedLocked()
        val doc = SyncPrefs.spaceDoc(app) ?: return@withLock 0
        val actor = SyncPrefs.deviceId(app)
        if (actor != doc.ownerDevice) throw SyncFormatException("not-owner")
        val remove = doc.leftDevices
        if (remove.isEmpty()) return@withLock 0
        val versions = repo.loadVersions()
        val maxByDevice = remove.associateWith { d -> versions.filter { it.deviceId == d }.maxOfOrNull { it.seq } ?: 0L }
        val next = SpaceDocMerge.rotateAll(doc, actor, remove, maxByDevice)
            ?: throw SyncFormatException("not-owner")
        applyRotationLocked(space, next)
        SyncPrefs.setLastResult(app, "已换锁：旧配对码作废，其余设备请用新配对码重新加入")
        remove.size
    }

    private fun applyRotationLocked(oldSpace: SyncSpace, nextDoc: SpaceDoc) {
        val withMeta = oldSpace.copy(
            spaceName = nextDoc.name,
            ownerDevice = nextDoc.ownerDevice,
            epoch = maxOf(0, nextDoc.epoch - 1),
            revision = nextDoc.revision
        )
        val rotated = PairCode.rotate(withMeta, receiveTopics())
        SyncPrefs.saveRotatedSpace(app, rotated.copy(epoch = nextDoc.epoch, revision = nextDoc.revision))
        SyncPrefs.saveSpaceDoc(app, nextDoc.copy(publisher = ""))
        // 换锁后马上触发一次自动同步：把新的受保护文档发布到新主题（不等域主手动点同步/重开 App）。
        SyncAutoSync.request(app)
    }

    /**
     * 用域主的新配对码重新加入（保留本机数据）：同一空间、更新的换锁代数才允许；
     * 只换钥匙/主题/空间名/域主/代数 + 重置联网游标，本机待办、版本、勾选设置全部保留。
     * 重新加入后本机先按「待分配」等域主确认，收到域主的新快照后恢复角色。
     */
    @Synchronized
    fun rejoinSpace(rawCode: String): SyncSpace = SyncGate.withLock {
        if (SyncPrefs.space(app) == null) throw SyncFormatException("not-enabled")
        ensureMigratedLocked()
        val cur = SyncPrefs.space(app)!!
        val decoded = PairCode.decode(rawCode)
        if (decoded.spaceId != cur.spaceId) throw SyncFormatException("not-same-space")
        val doc = SyncPrefs.spaceDoc(app) ?: throw SyncFormatException("not-enabled")
        if (decoded.epoch <= doc.epoch) throw SyncFormatException("code-not-newer")
        val deviceId = SyncPrefs.deviceId(app)
        val name = decoded.spaceName?.takeIf { SyncSpaceName.valid(it) != null } ?: doc.name
        val owner = decoded.ownerDevice.ifEmpty { doc.ownerDevice }
        // B7：重新配对后不再保留旧设备名单（被移出/旧角色会残留）。只留本机（先待分配/域主自己），
        // 收到域主的新文档（revision 相同或更高）时按它的权威设备表整体替换。
        val devices = listOf(
            SpaceDevice(
                deviceId, SyncPrefs.deviceName(app),
                if (deviceId == owner) SyncRole.OWNER else SyncRole.PENDING,
                allDaySync = true
            )
        )
        val nextDoc = doc.copy(
            name = name, ownerDevice = owner, epoch = decoded.epoch, legacyClaim = false,
            devices = devices, publisher = "", revision = decoded.revision
        )
        SyncPrefs.saveRotatedSpace(
            app,
            decoded.copy(
                spaceName = name, ownerDevice = owner, epoch = decoded.epoch,
                revision = decoded.revision
            )
        )
        SyncPrefs.saveSpaceDoc(app, nextDoc)
        SyncPrefs.setLastResult(app, "已用新配对码重新加入「$name」（本机数据保留）")
        SyncAutoSync.request(app)
        decoded
    }

    /**
     * 主动退出：退出方先发一条「我已退出」公告（域主会看到并提示换锁），然后立即在本机停用并保留全部本机数据。
     * 域主必须先转让域主（不能主动退出）。返回退出公告是否成功发出（没网时为 false，请让域主手动换锁）。
     */
    fun exitSpace(): Boolean {
        val noticePrepared = SyncGate.withLock<Boolean> {
            val space = SyncPrefs.space(app) ?: throw SyncFormatException("not-enabled")
            ensureMigratedLocked()
            val doc = SyncPrefs.spaceDoc(app) ?: return@withLock false
            val actor = SyncPrefs.deviceId(app)
            if (doc.roleOf(actor) == SyncRole.OWNER) throw SyncFormatException("owner-must-transfer")
            val next = doc.copy(leftDevices = doc.leftDevices + actor, publisher = "")
            SyncPrefs.saveSpaceDoc(app, next)
            true
        }
        var notified = false
        if (noticePrepared) {
            try {
                // 只发布带「我已退出」的快照，不拉/应用对方快照：否则域主文档会把刚写的退出公告覆盖掉，
                // 非域主快照又可能让本机因 leftDevices 把自己已收到的同步副本清掉。
                val result = syncNow(pullIncoming = false)
                notified = result.ok && result.sent > 0
            } catch (e: Exception) {
                notified = false
            }
        }
        disable()
        return notified
    }

    /**
     * 停用：只清同步配置、密钥、版本表、日历映射/待重试队列；账本 todos 与系统日历一概不动
     * （之前收进「同步日程」的镜像事件留在本机日历里，成为普通本地日程）。
     */
    @Synchronized
    fun disable() = SyncGate.withLock {
        SyncPrefs.clear(app)
        val db = repo.database()
        db.beginTransaction()
        try {
            SyncDb.clear(db)
            SyncDb.clearPending(db)
            SyncDb.clearOrphans(db)
            SyncDb.clearCalendarMaps(db)
            SyncDb.clearPendingEvents(db)
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    /**
     * 把当前账本里还在的（以及还留着原字段的已删除）待办，各自生成第一条版本。
     * 新建空间时：这些就是本机账本的全部初始状态。
     * 加入空间时：先作为本机自己的分支；第一次导入时再按「标题 + 开始时间」精确口径认到规范编号下。
     * M6：已删除但还没被物理清掉的行也做墓碑版本（保留原字段），加入前删掉的同一条不会因旧版本复活。
     * M5：字段不合法跳过的条数记进 SyncPrefs.bootstrapSkipped，在状态里可见。
     */
    private fun bootstrapVersions() {
        val deviceId = SyncPrefs.deviceId(app)
        if (!SyncIds.isHexId(deviceId)) return
        val db = repo.database()
        val rows = store.allWithDeleted()
        var skipped = 0
        db.beginTransaction()
        try {
            // 新空间：旧的同步暂存表里如果还有东西先清掉（停用会清；这里兜底）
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
                // 新规则：默认不勾。只有已勾选（含旧已同步事项迁移后）的事项才生成同步版本。
                val policyEnabled = SyncPrefs.spaceDoc(app)?.metaOf(syncId)?.policy?.enabled == true
                if (!policyEnabled) continue
                val active = row.status == STATUS_ACTIVE
                val content = TodoContent(
                    row.title, row.startMillis, row.durationMinutes, row.note, row.repeat.name, active,
                    allDay = row.allDay
                ).normalized()
                if (SyncValidate.content(content) != null) {
                    skipped++
                    continue
                }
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
        SyncPrefs.setBootstrapSkipped(app, skipped)
    }

    /** 导出：全部版本 → 规范快照 → 压缩 → AES-256-GCM 加密。导出前先把本机系统日历的新改动捕捉进版本。 */
    fun exportPackage(): ExportResult = SyncGate.withLock {
        val space = SyncPrefs.space(app) ?: throw SyncFormatException("not-enabled")
        ensureMigratedLocked()
        captureCalendarLocked()
        val deviceId = SyncPrefs.deviceId(app)
        val doc = SyncPrefs.spaceDoc(app)
        val all = repo.loadVersions()
        val outgoingDoc = doc?.touchLocal(deviceId, SyncPrefs.deviceName(app), System.currentTimeMillis())
        // 未勾选 / 待分配 / 不在名单内的版本永不进任何导出快照。
        val versions = SyncBellnoteAllDay.filterOutgoingVersions(outgoingDoc, all, deviceId)
        if (versions.size >= SyncLimits.MAX_VERSIONS) throw SyncFormatException("too-many-versions")
        val publishDoc = outgoingDoc?.copy(publisher = deviceId)
        val snapshot = SyncSnapshot.encode(versions, publishDoc)
        val encrypted = SyncCrypto.encrypt(snapshot, space.keyBytes())
        SyncPrefs.setLastResult(app, "已导出同步包：${versions.size} 个版本，${encrypted.size} 字节")
        ExportResult(encrypted, versions.size)
    }

    /**
     * 只读检查一个同步包并算出预览（H2）：保存原始字节 + 当时状态摘要。
     * 任何校验失败都在这里抛错，不碰账本。调用方应在后台线程跑（SyncOps）。
     */
    fun inspectImport(packageBytes: ByteArray): ImportInspection = SyncGate.withLock {
        inspectImportLocked(packageBytes)
    }

    private fun inspectImportLocked(packageBytes: ByteArray): ImportInspection {
        val space = SyncPrefs.space(app) ?: throw SyncFormatException("not-enabled")
        ensureMigratedLocked()
        val snapshot = SyncCrypto.decrypt(packageBytes, space.keyBytes())
        val (rawIncoming, incomingDoc) = SyncSnapshot.decodeWithDoc(snapshot)
        // 范围不匹配：仅 Bellnote 空间里出现系统日历记录 → 直接拒绝（不静默接收、不写本机）
        if (SyncPrefs.scope(app) == SyncScope.BELLNOTE && rawIncoming.any { it.content.kind == TodoContent.KIND_CALENDAR }) {
            throw SyncFormatException("scope-mismatch")
        }
        // 预览前先捕捉本机系统日历的新改动（只新增本机版本，不改用户数据），保证预览与确认同一口径
        captureCalendarLocked()
        val deviceId = SyncPrefs.deviceId(app)
        val localDoc = SyncPrefs.spaceDoc(app)
        val prepared = SyncDocMergeEngine.prepare(
            localDoc = localDoc ?: SpaceDoc(name = SyncSpaceName.DEFAULT_OLD_SPACE, ownerDevice = deviceId),
            localVersions = repo.loadVersions(),
            incomingVersions = rawIncoming,
            incomingDoc = incomingDoc,
            sender = incomingDoc?.publisher ?: "",
            localDevice = deviceId,
            localName = SyncPrefs.deviceName(app),
            now = System.currentTimeMillis()
        )
        val doc = prepared.doc
        val localVersions = prepared.localVersions
        val incoming = prepared.incomingVersions
        val knownIds = HashSet<String>()
        for (v in localVersions) knownIds.add(v.todoId)
        for (v in incoming) knownIds.add(v.todoId)
        val active = LinkedHashMap<String, TodoContent>()
        for (row in store.all()) {
            if (row.syncId.isBlank() || row.syncId !in knownIds) continue
            if (!active.containsKey(row.syncId)) {
                active[row.syncId] = TodoContent(
                    row.title, row.startMillis, row.durationMinutes, row.note, row.repeat.name, true,
                    allDay = row.allDay
                ).normalized()
            }
        }
        // 系统日历记录不在 todos 账本里：当前本机呈现以版本集合的 outcome 为准（冲突时是共同祖先）
        for (o in SyncLedger(localVersions).outcomes()) {
            val c = o.content
            if (c != null && c.isCalendar) active[o.todoId] = c.normalized()
        }
        val plan = ImportPlanner.plan(
            localVersions, active.entries.map { it.key to it.value }, incoming, deviceId
        )
        return ImportInspection(packageBytes.copyOf(), plan, doc, prepared.rejectedUnauthorized)
    }

    /**
     * 用户确认后才调（H2）：在 SyncGate 内**重新读取本机状态并重算**；
     * 摘要与预览时不一致 → 抛 preview-stale，什么都不改，让用户重新预览。
     * 一致 → 版本表 + rekey + todos 增改删在同一个 SQLite 事务里提交（H4），
     * 然后把系统日历的写入按待重试队列处理；写失败的条数如实返回。
     */
    /** Compare docs ignoring lastSyncAt: prepare() stamps it with a new now on every preview/confirm call. */
    private fun applyCompareDoc(doc: SpaceDoc?): String? = doc?.let {
        SpaceDocCodec.encode(it.copy(devices = it.devices.map { d -> d.copy(lastSyncAt = 0L) }))
    }

    fun applyImport(inspection: ImportInspection, requestAutoSync: Boolean = true): ApplyReport = SyncGate.withLock {
        val fresh = inspectImportLocked(inspection.bytes)
        if (fresh.plan.fingerprint != inspection.plan.fingerprint ||
            applyCompareDoc(fresh.doc) != applyCompareDoc(inspection.doc)
        ) {
            throw SyncFormatException("preview-stale")
        }
        val db = repo.database()
        val deviceId0 = SyncPrefs.deviceId(app)
        val reviveIds = reviveIdsFor(fresh.plan.outcomes, fresh.plan.mergedVersions)
        val hiddenIds = repo.loadVersions().map { it.todoId }.distinct()
            .filter { !SyncVisibility.localVisible(fresh.doc, it, deviceId0) }.toSet()
        var added = 0
        var changed = 0
        var deleted = 0
        db.beginTransaction()
        try {
            for ((from, to) in fresh.plan.rekeys) repo.relinkLedger(db, from, to)
            SyncDb.replaceAll(db, fresh.plan.mergedVersions)
            val applied = applyLedgerLocked(db, fresh.plan.outcomes, reviveIds)
            added = applied.added
            changed = applied.changed
            deleted = applied.deleted
            // 被移出名单 / 取消勾选的事项：非创建者本机的同步副本删掉（只删同步副本，绝不动用户自己记的原件）。
            if (hiddenIds.isNotEmpty()) cleanupInvisibleLocked(db, hiddenIds)
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
        if (fresh.doc != null) {
            SyncPrefs.saveSpaceDoc(app, fresh.doc)
            // 域主在设备列表里给我改了显示名：采用它（之后我自己再改名照常生效）。
            val authoritativeName = fresh.doc.device(deviceId0)?.name.orEmpty()
            if (authoritativeName.isNotBlank() && authoritativeName != SyncPrefs.deviceName(app)) {
                SyncPrefs.setDeviceName(app, authoritativeName)
            }
        }
        // 事务成功提交后才解除「删过不许复活」：对端在冲突里选活版本、且新版本严格覆盖本机墓碑。
        for (id in reviveIds) SyncPrefs.unmarkDeletedForever(app, id)
        val calendarFailures = processPendingCalendarLocked() + reconcileCalendarLocked()
        refreshSummaryCacheLocked()
        // 报告口径用与预览同一份 diff（含系统日历记录；applyLedgerLocked 只落 Bellnote 账本）
        val reportDiff = fresh.plan.diff
        val text = "导入：新增 ${reportDiff.added} / 修改 ${reportDiff.changed} / 删除 ${reportDiff.deleted} / 冲突 ${reportDiff.conflicts}" +
            if (fresh.rejectedUnauthorized > 0) " / 拒绝越权版本 ${fresh.rejectedUnauthorized}" else ""
        SyncPrefs.setLastResult(app, text)
        // 同步把数据落进日历/账本后，通知正开着的首页重查列表（以前安卓要切走再回来才看得到新事项）
        if (reportDiff.added > 0 || reportDiff.changed > 0 || reportDiff.deleted > 0) {
            TodoEvents.notifyChanged("同步")
        }
        // 离线导入 / 用户确认后（事务已提交）→ 自动联网一次；在线收回来的包在 syncNow 末尾
        // 统一按“状态是否还要回发”决定，不再从远端落库反过来触发一轮。
        if (requestAutoSync) SyncAutoSync.request(app)
        ApplyReport(
            diff = ImportDiff(reportDiff.added, reportDiff.changed, reportDiff.deleted, reportDiff.conflicts, reportDiff.conflictIds),
            calendarFailures = calendarFailures,
            rejectedUnauthorized = fresh.rejectedUnauthorized
        )
    }

    /** 打开 App / 首页时调用的幂等恢复：先捕捉系统日历改动，重算账本 + 重试日历队列（H4）。 */
    fun recoverAll(): MaterializeReport = SyncGate.withLock<MaterializeReport> {
        if (SyncPrefs.space(app) == null) return MaterializeReport(0, 0, 0, 0)
        ensureMigratedLocked()
        captureCalendarLocked()
        val db = repo.database()
        val deviceId = SyncPrefs.deviceId(app)
        val doc = SyncPrefs.spaceDoc(app)
        var added = 0
        var changed = 0
        var deleted = 0
        var reviveIds: Set<String> = emptySet()
        db.beginTransaction()
        try {
            val all = SyncDb.loadAll(db)
            val hiddenIds = all.map { it.todoId }.distinct()
                .filter { !SyncVisibility.localVisible(doc, it, deviceId) }.toSet()
            val visible = SyncVisibility.filterLocalVersions(doc, all, deviceId)
            if (hiddenIds.isNotEmpty()) {
                // B4：隐藏事项的版本必须一起从暂存表删掉，否则后面的对账/物化会把已移出名单的副本又写回来。
                SyncDb.replaceAll(db, visible)
                cleanupInvisibleLocked(db, hiddenIds)
            }
            // B5：已勾选但本机缺版本的旧待办（例如上次写一半）在这里补写；失败下次再试。
            repairMissingVersionsLocked(db)
            val visibleNow = SyncVisibility.filterLocalVersions(doc, SyncDb.loadAll(db), deviceId)
            val outcomes = SyncLedger(visibleNow).outcomes()
            reviveIds = reviveIdsFor(outcomes, visibleNow)
            val applied = applyLedgerLocked(db, outcomes, reviveIds)
            added = applied.added
            changed = applied.changed
            deleted = applied.deleted
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
        for (id in reviveIds) SyncPrefs.unmarkDeletedForever(app, id)
        val failures = processPendingCalendarLocked() + reconcileCalendarLocked()
        refreshSummaryCacheLocked()
        if (added > 0 || changed > 0 || deleted > 0) TodoEvents.notifyChanged("同步恢复")
        MaterializeReport(added, changed, deleted, failures)
    }

    /** 兼容旧名字：等价于 recoverAll()（幂等）。 */
    fun materializeAll(): MaterializeReport = recoverAll()

    /** 用户选定了某个 head：生成覆盖所有旧分支的新版本 → 写回账本与日历（同事务 + 队列）。 */
    @Synchronized
    fun resolveConflict(todoId: String, chosenKey: String): Boolean = SyncGate.withLock<Boolean> {
        val deviceId = SyncPrefs.deviceId(app)
        if (!SyncIds.isHexId(deviceId)) return false
        val doc = SyncPrefs.spaceDoc(app)
        // 冲突只由域主 / 管理者处理；成员不能选边（两份都留，等域主/管理者处理）。
        if (doc != null && !SyncAccessRules.canResolveConflict(doc.roleOf(deviceId))) return false
        val versions = repo.loadVersions()
        val ledger = SyncLedger(SyncVisibility.filterLocalVersions(doc, versions, deviceId))
        val outcome = ledger.outcome(todoId)
        if (!outcome.conflict) return false
        val floor = versions.filter { it.deviceId == deviceId }.maxOfOrNull { it.seq } ?: 0L
        var seq = SyncPrefs.allocateSeq(app)
        while (seq <= floor) seq = SyncPrefs.allocateSeq(app)
        ledger.resolve(todoId, chosenKey, deviceId, seq)
        val resolvedOutcome = ledger.outcome(todoId)
        // 冲突页明确选了「还活着」的版 → 本次允许通过删除拦截；但标记要等事务成功提交后才解除，
        // 不能先清 deleted_forever 再事务（失败/被杀会留下已解标但新版本没落库的半写窗口）。
        val resolvingLive = resolvedOutcome.content?.present == true
        val db = repo.database()
        db.beginTransaction()
        try {
            SyncDb.replaceAll(db, ledger.all())
            applyLedgerLocked(db, listOf(resolvedOutcome), if (resolvingLive) setOf(todoId) else emptySet())
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
        if (resolvingLive) SyncPrefs.unmarkDeletedForever(app, todoId)
        processPendingCalendarLocked()
        reconcileCalendarLocked()
        refreshSummaryCacheLocked()
        SyncPrefs.setLastResult(app, "已选定冲突版本，并生成覆盖所有旧分支的新版本")
        TodoEvents.notifyChanged("同步选版本")
        SyncAutoSync.request(app)
        true
    }

    // ---------------- 联网中转（ntfy 专用随机主题，只搬 AES-GCM 密文分片） ----------------

    /** 发送/摘要用同一份「本机已自报全天能力」的文档（不改 lastSyncAt 的持久值）。 */
    private fun outgoingDocLocked(): SpaceDoc? {
        val doc = SyncPrefs.spaceDoc(app) ?: return null
        return doc.touchLocal(SyncPrefs.deviceId(app), SyncPrefs.deviceName(app), System.currentTimeMillis())
    }

    private fun outgoingVersionsLocked(): List<SyncVersion> =
        SyncBellnoteAllDay.filterOutgoingVersions(outgoingDocLocked(), repo.loadVersions(), SyncPrefs.deviceId(app))

    /** 本机要发布的完整文档（带发布者设备号；不更新时间，保证摘要稳定）。 */
    private fun publishDocLocked(): SpaceDoc? {
        val doc = SyncPrefs.spaceDoc(app) ?: return null
        return doc.copy(publisher = SyncPrefs.deviceId(app))
    }

    private fun stateDigestLocked(): String =
        SyncStateDigest.of(outgoingVersionsLocked(), outgoingDocLocked())

    private fun persistTrackerLocked(tracker: RemoteSyncTracker) {
        SyncPrefs.setPublishedDigest(app, tracker.publishedDigest())
        SyncPrefs.setLastPublishedAt(app, tracker.publishedAt())
        SyncPrefs.setSeenSnapshotIds(app, tracker.seenSnapshotIds())
        SyncPrefs.setBackfillPending(app, tracker.backfillPending())
    }

    /**
     * 一次联网同步（必须在 SyncOps 后台线程调；网络 IO 在 SyncGate 外，DB/加解密/应用在门闩内串行）：
     * ① GET 专用 topic 的缓存 NDJSON → 按 snapshotId 组完整密文包 → 没见过的快照逐个
     *    inspectImport → applyImport（沿用已有指纹复核 / 冲突保留 / pending 队列，不产回声）；
     * ② 只有「本地状态变了 / 还没发布过」「收到的新快照缺本机版本（要回补）」或缓存短期刷新时间到了，
     *    才发自己的整份密文快照。首次之后按服务器消息时间做增量游标（重叠 2 分钟防漏边），
     *    不每次都下载整份缓存（缓存可能超过响应上限）；重复/旧快照靠已验证的 snapshotId 忽略。
     * 发布中途失败不写 published_digest / last_published_at，下次会重新导出新 nonce 的整包重发；不写假成功。
     */
    fun syncNow(pullIncoming: Boolean = true): NetSyncResult {
        val space = SyncPrefs.space(app) ?: return NetSyncResult(false, error = "not-enabled")
        val tracker = RemoteSyncTracker(
            SyncPrefs.publishedDigest(app),
            SyncPrefs.seenSnapshotIds(app),
            SyncPrefs.backfillPending(app),
            SyncPrefs.lastPublishedAt(app)
        )
        val wire = NtfySyncWire(space.server, space.topic)
        SyncGate.withLock { ensureMigratedLocked() }
        // 范围 all：每次同步触发（自动/手动）先捕捉本机系统日历改动（写成本机版本）再交换；
        // 同时重试上次没落成功的镜像 / 恢复被本地误改误删的只读镜像。
        if (SyncPrefs.scope(app) == SyncScope.ALL_CALENDAR) {
            SyncGate.withLock {
                try {
                    captureCalendarLocked()
                    reconcileCalendarLocked()
                } catch (e: Exception) {
                    Log.w(TAG, "同步前捕捉系统日历失败：${e.javaClass.simpleName}")
                }
            }
        }
        val previousCursor = SyncPrefs.lastFetchSeconds(app)
        // 退出公告只发不拉：拉下来的对方快照会改写 leftDevices 或触发隐藏清理，退出方不应在此时应用它们。
        val fetched: List<SyncRemoteMessage> = if (!pullIncoming) {
            emptyList()
        } else try {
            wire.fetchMessages(previousCursor)
        } catch (e: SyncWireException) {
            SyncPrefs.setLastNetError(app, e.reason)
            SyncPrefs.setLastNetErrorAt(app, System.currentTimeMillis())
            return NetSyncResult(false, error = e.reason)
        } catch (e: Exception) {
            val code = "net-" + e.javaClass.simpleName
            SyncPrefs.setLastNetError(app, code)
            SyncPrefs.setLastNetErrorAt(app, System.currentTimeMillis())
            return NetSyncResult(false, error = code)
        }
        // 游标只用服务器消息时间且向前重叠 2 分钟（在 NtfySyncWire 里）；同一秒/重复消息靠已验证的 snapshotId 去重。
        // 拉取失败不改游标；清空缓存后旧游标仍合法（服务器只返回当前还在缓存里的消息）。
        // 游标要等本批真正处理完并在 persisted tracker 之后才落盘；否则中途崩溃会跳过尚未应用的包。

        var added = 0
        var changed = 0
        var deleted = 0
        var received = 0
        var ignored = 0
        var rejected = 0
        var publishLines: List<String>? = null
        var publishDigest = ""
        var publishSnapshotId = ""
        var error: String? = null
        var advanceCursor = true
        var pendingChunkTime = 0L

        SyncGate.withLock {
            if (SyncPrefs.space(app) == null) {
                error = "not-enabled"
                return@withLock
            }
            val grouper = SyncEnvelopeGrouper()
            for (m in fetched) grouper.offer(m.body, m.timeSeconds)
            val newestFetchedSecond = fetched.maxOfOrNull { it.timeSeconds } ?: 0L
            if (newestFetchedSecond > SyncEnvelopeGrouper.PENDING_CHUNK_GRACE_SECONDS) {
                grouper.dropPendingOlderThan(newestFetchedSecond - SyncEnvelopeGrouper.PENDING_CHUNK_GRACE_SECONDS)
            }
            for ((snapId, pkg) in grouper.completedSnapshots()) {
                val snapshotBytes = try {
                    SyncCrypto.decrypt(pkg, space.keyBytes())
                } catch (e: SyncFormatException) {
                    // 坏包 / 错钥匙 / 被篡改：安全忽略，不改本地
                    if (tracker.isNew(snapId)) {
                        tracker.markSeen(snapId)
                        ignored++
                    }
                    continue
                }
                if (!tracker.isNew(snapId)) continue
                try {
                    val inspection = inspectImport(pkg)
                    // 远端落库不再从 applyImport 反向排一轮自动同步；本轮末尾统一判断是否回发。
                    val report = applyImport(inspection, requestAutoSync = false)
                    added += report.diff.added
                    changed += report.diff.changed
                    deleted += report.diff.deleted
                    rejected += report.rejectedUnauthorized
                    received++
                    tracker.markSeen(snapId)
                    // 不能拿“快照里的全部原始版本”算：接收方会按自己的可见名单/角色/待分配过滤掉一些。
                    // 用准备阶段已按接收方口径过滤并 relabel 的 incomingVersions + 合并后文档，和 stateDigest 同口径。
                    val snapDigest = SyncStateDigest.of(inspection.plan.incomingVersions, SyncPrefs.spaceDoc(app))
                    tracker.onIncomingApplied(snapDigest, stateDigestLocked())
                } catch (e: SyncFormatException) {
                    if (e.code == "preview-stale") {
                        error = "sync-stale"
                        // 这一份没应用，不能把游标越过它；下一轮会从旧位置重拉，其他已应用/seen 的会幂等跳过。
                        advanceCursor = false
                    } else {
                        tracker.markSeen(snapId)
                        ignored++
                    }
                }
            }
            pendingChunkTime = grouper.pendingMinTimeSeconds() ?: 0L
            val localDigest = stateDigestLocked()
            if (tracker.shouldPublish(localDigest)) {
                try {
                    val deviceIdNow = SyncPrefs.deviceId(app)
                    val pubDoc = publishDocLocked()?.touchLocal(deviceIdNow, SyncPrefs.deviceName(app), System.currentTimeMillis())
                    val snapshot = SyncSnapshot.encode(outgoingVersionsLocked(), pubDoc)
                    val encrypted = SyncCrypto.encrypt(snapshot, space.keyBytes())
                    val snapshotId = SyncIds.newId()
                    publishLines = SyncEnvelope.pack(encrypted, snapshotId)
                    publishDigest = localDigest
                    publishSnapshotId = snapshotId
                } catch (e: SyncFormatException) {
                    error = e.code
                }
            }
            persistTrackerLocked(tracker)
            // 游标只和“这一批是否处理成”有关，和发布成功/过大无关（远端已应用不能因为本地包太大就每轮重拉）。
            // seen/摘要先落盘；之后被杀也只会按 seen 幂等跳过。有没拼齐的分片时，游标退到它最早那片
            // （最多停在旧游标），下一轮重叠拉取还能补齐；超过 10 分钟的旧半包由 grouper 丢掉，不长期卡游标。
            if (advanceCursor) {
                var nextCursor = SyncCursor.advance(previousCursor, fetched)
                if (pendingChunkTime > 0L) {
                    nextCursor = if (previousCursor > 0L) minOf(nextCursor, maxOf(previousCursor, pendingChunkTime))
                    else minOf(nextCursor, pendingChunkTime)
                }
                if (nextCursor > previousCursor) SyncPrefs.setLastFetchSeconds(app, nextCursor)
            }
        }
        if (error == "not-enabled") return NetSyncResult(false, error = error)
        var sent = 0
        val lines = publishLines
        if (lines != null) {
            var allOk = true
            for (line in lines) {
                val okOne = try {
                    wire.publish(line)
                } catch (e: Exception) {
                    false
                }
                if (!okOne) {
                    allOk = false
                    break
                }
            }
            if (allOk) {
                SyncGate.withLock {
                    tracker.onPublished(publishDigest, publishSnapshotId)
                    persistTrackerLocked(tracker)
                }
                sent = 1
            } else {
                error = "publish-failed"
            }
        }
        val conflicts = try {
            SyncGate.withLock {
                val doc = SyncPrefs.spaceDoc(app)
                val deviceId = SyncPrefs.deviceId(app)
                SyncLedger(SyncVisibility.filterLocalVersions(doc, repo.loadVersions(), deviceId)).conflicts().size
            }
        } catch (e: Exception) {
            0
        }
        val ok = error == null
        if (ok) {
            SyncPrefs.setLastNetSuccessAt(app, System.currentTimeMillis())
            SyncPrefs.setLastNetError(app, "")
            val summary = StringBuilder("新增 $added / 修改 $changed / 删除 $deleted / 冲突 $conflicts")
            if (rejected > 0) summary.append(" · 拒绝越权版本 $rejected")
            if (sent > 0) summary.append(" · 已发送")
            if (received > 0) summary.append(" · 收到 $received 份")
            if (ignored > 0) summary.append(" · 忽略 $ignored 份坏/旧包")
            SyncPrefs.setLastNetSummary(app, summary.toString())
        } else {
            SyncPrefs.setLastNetError(app, error ?: "unknown")
            SyncPrefs.setLastNetErrorAt(app, System.currentTimeMillis())
        }
        return NetSyncResult(ok, added, changed, deleted, conflicts, received, sent, error, rejected)
    }

    // ---------------- 账本（纯 DB，事务内） ----------------

    private data class LedgerApplyCounts(val added: Int, val changed: Int, val deleted: Int)

    /** 对端 resolve 出覆盖本机墓碑的活版本：本次允许通过 deleted_forever，事务成功后才解标。 */
    private fun reviveIdsFor(outcomes: List<TodoOutcome>, versions: Collection<SyncVersion>): Set<String> {
        val localDevice = SyncPrefs.deviceId(app)
        return outcomes.asSequence().filter {
            SyncPrefs.isDeletedForever(app, it.todoId) &&
                SyncAccessRules.resolvedLiveReplacesLocalTombstone(it, localDevice, versions)
        }.map { it.todoId }.toSet()
    }

    /**
     * 把合并结论写进 todos 账本行（只改行，不写版本、不碰系统日历）。
     * 必须在调用方已开的 SQLite 事务里调；同步层写行一律走 applyRemote*（不产回声版本）。
     * [allowRevive] 仅限本次已由对端 resolve 活版本严格覆盖本机墓碑的事项；事务成功前不解除标记。
     */
    private fun applyLedgerLocked(
        db: SQLiteDatabase,
        outcomes: List<TodoOutcome>,
        allowRevive: Set<String> = emptySet()
    ): LedgerApplyCounts {
        var added = 0
        var changed = 0
        var deleted = 0
        val activeById = HashMap<String, LocalTodo>()
        for (row in store.all()) {
            if (row.syncId.isNotBlank()) activeById.putIfAbsent(row.syncId, row)
        }
        for (o in outcomes) {
            // 系统日历记录绝不放 TodoStore（对账/收件/编辑页都不该把它当 Bellnote 待办）
            if (o.heads.firstOrNull()?.content?.isCalendar == true) continue
            val desired = o.content?.normalized()?.takeIf { it.present }
            val activeRow = activeById[o.todoId]
            val current = activeRow?.let { contentOf(it) }
            if (desired != null) {
                // 本机亲手删过：普通旧活版本回声不许复活；只有对端 resolve 出严格覆盖本机墓碑的
                // 活版本（调用方已在事务成功后才解标）才放行。
                if (SyncPrefs.isDeletedForever(app, o.todoId) && o.todoId !in allowRevive) continue
                if (current != null && current == desired) continue
                if (activeRow == null) {
                    val stale = store.findBySyncId(o.todoId)
                    if (stale != null && stale.status == STATUS_DELETED) {
                        // 复活：旧 eventId 不能残留；先清掉并把旧事件排队删掉（防止两份）
                        val oldEvent = store.clearEventIdForSync(o.todoId)
                        if (oldEvent > 0) SyncDb.addOrphan(db, oldEvent)
                    }
                }
                store.applyRemoteUpsert(o.todoId, toSpec(desired), -1L)
                if (activeRow != null) changed++ else added++
                SyncDb.addPending(db, o.todoId)
            } else {
                if (activeRow == null) continue
                // 远端墓碑只删「同步收到的副本」；本机自己记的原件（manual/ntfy/shot/baseline）绝不被远端删掉。
                // 老数据创建者归域主、可能认不准时，这条保护避免把真正创建者本机那份误删。
                // 例外：墓碑就是本机自己写的（本机亲手删的）→ 必须生效；否则原件会赖着不走、下一轮又被同步出来。
                val mineAuthored = o.heads.any { it.deviceId == SyncPrefs.deviceId(app) && !it.content.present }
                val localDeviceNow = SyncPrefs.deviceId(app)
                val creatorNow = SyncPrefs.spaceDoc(app)?.creatorOf(o.todoId).orEmpty()
                // 不是创建者的设备：创建者删了，自己那条 manual 同名件也要删；创建者的原件仍受保护。
                val shouldDelete = SyncAccessRules.shouldApplyRemoteTombstone(
                    activeRow.source == SOURCE_SYNC, localDeviceNow, creatorNow, mineAuthored
                )
                if (!shouldDelete) continue
                store.applyRemoteDelete(o.todoId)
                deleted++
                SyncDb.addPending(db, o.todoId)
            }
        }
        return LedgerApplyCounts(added, changed, deleted)
    }

    /**
     * 本机不能再看到的事项（被移出名单 / 取消勾选 / 待分配）：删掉同步副本与同步版本，
     * 但绝不动本机自己记的原件与系统日历原件；镜像副本进待删队列（下次重试）。
     */
    private fun cleanupInvisibleLocked(db: SQLiteDatabase, hiddenIds: Set<String>) {
        if (hiddenIds.isEmpty()) return
        val maps = SyncDb.loadCalendarMaps(db).associateBy { it.todoId }
        for (id in hiddenIds) {
            try {
                val row = store.findBySyncId(id)
                if (row != null && row.status == STATUS_ACTIVE && row.source == SOURCE_SYNC) {
                    store.applyRemoteDelete(id)
                    SyncDb.addPending(db, id)
                }
                val m = maps[id]
                if (m != null) {
                    if (!m.ownerLocal && m.eventId > 0) SyncDb.addOrphan(db, m.eventId)
                    db.delete(SyncSchema.TABLE_CALENDAR_MAP, "${SyncSchema.COL_TODO_ID} = ?", arrayOf(id))
                    SyncDb.removePendingEvent(db, id)
                }
            } catch (e: Exception) {
                Log.w(TAG, "清理不可见副本失败：${e.javaClass.simpleName}")
            }
        }
    }

    /**
     * B5 自动补写：某条已勾选、本机是创建者、账本里还有原件，但同步版本表里一条版本都没有
     * （例如上一次「勾选写版本」失败留下的半截状态）→ 用当前本机内容补一条版本。幂等。
     */
    private fun repairMissingVersionsLocked(db: SQLiteDatabase) {
        val doc = SyncPrefs.spaceDoc(app) ?: return
        val deviceId = SyncPrefs.deviceId(app)
        if (!SyncIds.isHexId(deviceId)) return
        if (doc.roleOf(deviceId) == SyncRole.PENDING) return
        val present = try {
            SyncDb.loadAll(db).map { it.todoId }.toSet()
        } catch (e: Exception) {
            return
        }
        for ((todoId, meta) in doc.events) {
            if (!meta.policy.enabled) continue
            val creator = meta.creatorDevice.takeIf { it.isNotEmpty() } ?: doc.ownerDevice
            if (creator != deviceId) continue
            if (todoId in present) continue
            val row = try {
                store.findBySyncId(todoId)?.takeIf { it.status == STATUS_ACTIVE }
            } catch (e: Exception) {
                null
            } ?: continue
            try {
                SyncLocalHook.onUpsert(app, db, todoId, contentOf(row))
            } catch (e: Exception) {
                Log.w(TAG, "补写缺失同步版本失败：${e.javaClass.simpleName}")
            }
        }
    }

    /**
     * 处理「日历待重试」与「孤儿事件」队列（H4 / M3）。
     * 幂等：内容已一致就不会再写；失败留在队列里下次再试；成功才清 eventId / 队列。
     * 返回处理完仍失败的条数。
     */
    private fun processPendingCalendarLocked(): Int {
        val db = repo.database()
        var failures = 0
        var orphanFailures = 0
        val readable = Prefs.hasCalendarReadPermission(app)

        // 1) 复活时清掉的旧事件号：能删就删；确认已经不存在也算完成。
        for (evId in SyncDb.orphanIds(db)) {
            try {
                if (readable && calendars.loadEvent(evId) == null) {
                    SyncDb.removeOrphan(db, evId)
                    continue
                }
                val ok = calendars.deleteEvent(evId)
                if (ok) {
                    SyncDb.removeOrphan(db, evId)
                } else if (readable && calendars.loadEvent(evId) == null) {
                    SyncDb.removeOrphan(db, evId)
                } else {
                    failures++
                    orphanFailures++
                }
            } catch (e: Exception) {
                failures++
                orphanFailures++
            }
        }
        // R1：孤儿旧事件没清掉之前，不给任何待办再新插事件（否则「旧的一份 + 新的一份」越积越多）
        val allowInsertFresh = orphanFailures == 0

        // 2) 待重试的待办。
        for (todoId in SyncDb.pendingIds(db)) {
            try {
                val row = store.findBySyncId(todoId)
                if (row == null) {
                    SyncDb.removePending(db, todoId)
                    continue
                }
                val desired = if (row.status == STATUS_ACTIVE) contentOf(row) else null
                if (desired != null && desired.present) {
                    val spec = toSpec(desired)
                    val calId = try {
                        calendars.defaultCalendarId()
                    } catch (e: Exception) {
                        -1L
                    }
                    if (calId <= 0 && row.eventId <= 0) {
                        failures++
                        continue
                    }
                    var done = false
                    val evId = row.eventId
                    if (evId > 0 && readable) {
                        // 读到事件：更新时用它自己的 calendarId，绝不拿目标/默认日历去更新已有事件。
                        // 读取异常：当「读不到」处理（不盲插、不写 CALENDAR_ID），保持原日历。
                        var readFailed = false
                        val existing = try {
                            calendars.loadEvent(evId)
                        } catch (e: Exception) {
                            readFailed = true
                            null
                        }
                        if (readFailed) {
                            done = calendars.updateEvent(
                                evId, spec, CalendarWriteRules.updateCalendarId(calId, null)
                            )
                            // update 失败：不盲插（M2），留在队列里等重试。
                        } else if (existing != null) {
                            done = calendars.updateEvent(
                                evId, spec, CalendarWriteRules.updateCalendarId(calId, existing.calendarId)
                            )
                        } else {
                            done = bindNewEvent(todoId, spec, calId, allowInsertFresh)
                        }
                    } else if (evId > 0) {
                        // 只有写权限读不到事件：传 <=0 让 updateEvent 不写 CALENDAR_ID，保持原日历。
                        done = calendars.updateEvent(
                            evId, spec, CalendarWriteRules.updateCalendarId(calId, null)
                        )
                    } else {
                        done = bindNewEvent(todoId, spec, calId, allowInsertFresh)
                    }
                    if (done) SyncDb.removePending(db, todoId) else failures++
                } else {
                    // 账本里不存在了：删掉日历事件；先确认旧事件是否还在。
                    val evId = row.eventId
                    if (evId <= 0) {
                        SyncDb.removePending(db, todoId)
                        continue
                    }
                    val exists = if (readable) {
                        try {
                            calendars.loadEvent(evId) != null
                        } catch (e: Exception) {
                            true
                        }
                    } else {
                        true
                    }
                    if (!exists) {
                        store.clearEventIdForSync(todoId)
                        SyncDb.removePending(db, todoId)
                        continue
                    }
                    val ok = try {
                        calendars.deleteEvent(evId)
                    } catch (e: Exception) {
                        false
                    }
                    if (ok) {
                        store.clearEventIdForSync(todoId)
                        SyncDb.removePending(db, todoId)
                    } else if (readable && calendars.loadEvent(evId) == null) {
                        store.clearEventIdForSync(todoId)
                        SyncDb.removePending(db, todoId)
                    } else {
                        failures++
                    }
                }
            } catch (e: Exception) {
                failures++
            }
        }
        return failures
    }

    /**
     * R1：先找「崩溃窗口遗留的未绑定自有事件」认领回来；没有才新插。
     * 新插后绑不上 eventId 时立刻把刚插的事件补偿删掉（不留下一次重试又插一条的孤儿）；
     * allowInsertFresh=false（有 orphan 没清掉）时只认领不新插。
     */
    private fun bindNewEvent(todoId: String, spec: TodoSpec, calId: Long, allowInsertFresh: Boolean): Boolean {
        try {
            val boundIds = store.activeEventIds()
            // 复核边缘：排队的 orphan 待删事件绝不能被「认领」回活跃行（否则 orphan 清理成功会把活事件删掉）
            val orphanIds = SyncDb.orphanIds(repo.database()).toSet()
            val orphan = calendars.findOwnEvents(spec.title, spec.startMillis).firstOrNull {
                it.startMillis == spec.startMillis && it.title == spec.title &&
                    it.id !in boundIds && it.id !in orphanIds
            }
            if (orphan != null && store.setEventIdForSync(todoId, orphan.id)) {
                return try {
                    // 认领孤儿：按孤儿事件自己的日历更新，不挪到当前目标日历。
                    calendars.updateEvent(
                        orphan.id, spec, CalendarWriteRules.updateCalendarId(calId, orphan.calendarId)
                    )
                } catch (e: Exception) {
                    false
                }
            }
        } catch (e: Exception) {
            // 认领失败不抛：下面按是否允许新插继续
        }
        if (!allowInsertFresh) return false
        return insertFreshAndBind(todoId, spec, calId)
    }

    private fun insertFreshAndBind(todoId: String, spec: TodoSpec, calId: Long): Boolean {
        // 新插事件仍使用目标日历（原行为）。
        val targetCalId = CalendarWriteRules.insertCalendarId(calId)
        if (targetCalId <= 0) return false
        val newId = try {
            calendars.insertEventFresh(spec, targetCalId)
        } catch (e: Exception) {
            -1L
        }
        if (newId <= 0) return false
        val bound = store.setEventIdForSync(todoId, newId)
        if (!bound) {
            // R1：绑不上 eventId → 把刚插的日历事件补偿删掉，别让每次重试都多一条
            val cleaned = try {
                calendars.deleteEvent(newId)
            } catch (e: Exception) {
                false
            }
            Log.w(TAG, "新插事件绑不上 eventId，补偿删除" + if (cleaned) "成功" else "失败")
            return false
        }
        return true
    }

    // ---------------- 系统日历（范围 all_calendar）：捕捉本机改动 + 落「同步日程」镜像 ----------------

    private fun startOfTodayLocal(): Long {
        val c = java.util.Calendar.getInstance()
        c.set(java.util.Calendar.HOUR_OF_DAY, 0)
        c.set(java.util.Calendar.MINUTE, 0)
        c.set(java.util.Calendar.SECOND, 0)
        c.set(java.util.Calendar.MILLISECOND, 0)
        return c.timeInMillis
    }

    private fun outcomeOfLocked(db: SQLiteDatabase, todoId: String): TodoOutcome? {
        val vs = SyncDb.loadForTodo(db, todoId)
        if (vs.isEmpty()) return null
        return SyncLedger(vs).outcome(todoId)
    }

    /** 在调用方已开启的事务里，为本设备新增一条系统日历版本（同一套版本向量/校验/序号）。 */
    private fun insertLocalCalendarVersionLocked(db: SQLiteDatabase, todoId: String, content: TodoContent): Boolean {
        val deviceId = SyncPrefs.deviceId(app)
        if (!SyncIds.isHexId(deviceId)) return false
        val existing = SyncDb.loadForTodo(db, todoId)
        val maxOwn = maxOf(
            SyncDb.maxDeviceSeq(db, deviceId),
            existing.maxOfOrNull { it.vector[deviceId] ?: 0L } ?: 0L
        )
        var seq = SyncPrefs.allocateSeq(app)
        while (seq <= maxOwn) seq = SyncPrefs.allocateSeq(app)
        val version = SyncVersion(todoId, deviceId, seq, VersionMath.extendVector(existing, deviceId, seq), content)
        if (SyncValidate.version(version) != null) return false
        SyncDb.insert(db, version)
        return true
    }

    /**
     * 只有「内容真的变了」才写本机版本：冲突未选时跳过（不替人选边）；内容相同不写（不产回声）。
     */
    private fun emitCalendarIfChangedLocked(db: SQLiteDatabase, todoId: String, desired: TodoContent): Boolean {
        // 未勾选（默认）的系统日历事项仅本机：不进同步版本 / 快照。
        if (SyncPrefs.spaceDoc(app)?.metaOf(todoId)?.policy?.enabled != true) return false
        val outcome = outcomeOfLocked(db, todoId)
        if (outcome != null && outcome.conflict) return false
        val current = outcome?.content
        if (desired.present) {
            if (current != null && CalendarScope.sameVisible(current, desired)) return false
        } else {
            if (current == null) return false
        }
        if (SyncValidate.content(desired) != null) return false
        return insertLocalCalendarVersionLocked(db, todoId, desired)
    }

    /**
     * 范围 all 时：扫描可写系统日历**及「同步日程」镜像**，把新增 / 改动 / 删除变成本设备的因果版本：
     *  - 新事件 → 新稳定同步号 + 映射；今天本地零点前已结束的不纳入；
     *  - 无参会人（readOnly=false）的镜像/原件是用户可编辑的记录：本地改/删都生成版本（B4 双向）；
     *  - 含参会人/归属不确定（readOnly=true）：只允许**真实 ownerDevice == 本机** 的那一端发布改动（B5/B8）；
     *    非归属镜像本地改删不产版本（下次同步恢复）。
     * B3：已映射事件的查询走三态（Found/Absent/Unavailable）；任何一行查询不可用 → 整轮不写任何墓碑/版本/映射。
     * 返回本次因超长/不合法跳过的系统事件条数（同步写入 SyncPrefs，界面可见）。
     */
    private fun captureCalendarLocked(): Int {
        if (SyncPrefs.scope(app) != SyncScope.ALL_CALENDAR) return 0
        if (SyncPrefs.space(app) == null) return 0
        val deviceId = SyncPrefs.deviceId(app)
        if (!SyncIds.isHexId(deviceId)) return 0
        if (!Prefs.hasCalendarReadPermission(app)) {
            SyncPrefs.setCalendarUnavailable(app, true)
            return SyncPrefs.skippedSystemEvents(app)
        }
        val allCalendars = try {
            calendars.listCalendars()
        } catch (e: Exception) {
            emptyList()
        }
        if (allCalendars.isEmpty()) {
            // 读不到可写日历列表：不能当成「全被删了」写墓碑
            SyncPrefs.setCalendarUnavailable(app, true)
            return SyncPrefs.skippedSystemEvents(app)
        }
        val db = repo.database()
        val maps = SyncDb.loadCalendarMaps(db)
        val mapByEventId = maps.filter { it.eventId > 0 }.associateBy { it.eventId }
        // 含镜像「同步日程」在内的可写日历（只排除 Bellnote 自己的「待办」日历）
        val writableIds = allCalendars.filter {
            it.accountName != CalendarRepository.ACCOUNT_NAME &&
                it.accountName != CalendarRepository.LEGACY_ACCOUNT_NAME
        }.map { it.id }.toSet()
        val todayStart = startOfTodayLocal()
        val ownEventIds = try {
            store.activeEventIds()
        } catch (e: Exception) {
            emptySet()
        }
        // B3/B7：候选用三态；null = 查询失败 → 整轮什么都不写
        val candidates = try {
            calendars.listScopeCandidateEventsOrNull(todayStart - 2 * 86_400_000L)
        } catch (e: Exception) {
            null
        }
        if (candidates == null) {
            SyncPrefs.setCalendarUnavailable(app, true)
            return SyncPrefs.skippedSystemEvents(app)
        }
        // 已映射事件的逐个三态查询；任何一行 Unavailable → 整轮中止（原子，不写任何墓碑/版本/映射）
        val lookups = HashMap<String, CalendarRepository.EventLookup>()
        for (row in maps) {
            if (row.eventId <= 0) continue
            val lk = try {
                calendars.lookupExternalEvent(row.eventId)
            } catch (e: Exception) {
                CalendarRepository.EventLookup.Unavailable
            }
            if (lk is CalendarRepository.EventLookup.Unavailable) {
                SyncPrefs.setCalendarUnavailable(app, true)
                return SyncPrefs.skippedSystemEvents(app)
            }
            lookups[row.todoId] = lk
        }
        SyncPrefs.setCalendarUnavailable(app, false)

        val missingRows = ArrayList<CalendarMapRow>()
        val liveByTodo = HashMap<String, ExternalCalendarEvent>()
        for (row in maps) {
            val lk = lookups[row.todoId] ?: continue
            if (lk is CalendarRepository.EventLookup.Found) {
                if (lk.event.calendarId in writableIds) liveByTodo[row.todoId] = lk.event
                else missingRows.add(row)
            } else if (lk is CalendarRepository.EventLookup.Absent) {
                missingRows.add(row)
            }
        }

        var skipped = 0
        var failed = 0
        val rebound = HashSet<String>()
        db.beginTransaction()
        try {
            // 1) 已映射的行（本机原件 + 同步日程镜像）：对照本机日历核对改动 / 删除
            for (row in maps) {
                val live = liveByTodo[row.todoId] ?: continue
                val outcome = outcomeOfLocked(db, row.todoId)
                val head = outcome?.content
                // 归属：沿用合并视图里记录的真实 ownerDevice（镜像编辑不能把归属改成自己 → 防漂移/防振铃）
                val owner = head?.ownerDevice?.takeIf { it.isNotEmpty() } ?: deviceId
                val baseContent = CalendarScope.toContent(live, owner)
                if (baseContent == null) {
                    // B6：本地被改成超长/不合法 → 不截断、不猜、不拿旧值反盖；计数等用户修正
                    skipped++
                    continue
                }
                // 已标过只读的记录保持只读（镜像本身不复制 Attendees，不能因为镜像没参会人就降级成可写）
                val readOnlyRecord = CalendarScope.readOnlyRecord(live.maybeAttendees, head?.readOnly == true)
                val content = if (readOnlyRecord && !baseContent.readOnly) baseContent.copy(readOnly = true) else baseContent
                val key = CalendarScope.originKey(live)
                if (row.originKey != key || row.calendarId != live.calendarId || row.readOnly != content.readOnly) {
                    SyncDb.saveCalendarMap(db, row.copy(originKey = key, calendarId = live.calendarId, readOnly = content.readOnly))
                }
                val headSig = head?.let { signatureForApply(it) } ?: ""
                val pendingRemote = row.appliedHash.isNotBlank() && head != null && headSig != row.appliedHash
                val unchanged = head != null && CalendarScope.sameVisible(head, content)
                // head 是墓碑（有版本、最新 head present=false；outcome.content==null 不等于「没有版本」）：
                // 这时本机旧事件/镜像还在只能是删除还没落库（失败/pending/崩溃窗口）→ 绝不发版本复活它。
                val headTombstone = outcome != null && !outcome.conflict && head == null && outcome.heads.isNotEmpty()
                val action = CalendarCapturePolicy.decide(
                    localDeviceId = deviceId,
                    isReadOnlyRecord = content.readOnly,
                    ownerDevice = owner,
                    livePresent = true,
                    headPresent = head != null,
                    headConflict = outcome?.conflict == true,
                    pendingRemote = pendingRemote,
                    unchanged = unchanged,
                    headTombstone = headTombstone
                )
                if (action == CalendarCapturePolicy.Action.EMIT_UPDATE) {
                    if (!emitCalendarIfChangedLocked(db, row.todoId, content)) {
                        val o = outcomeOfLocked(db, row.todoId)
                        if (o != null && o.conflict) {
                            // 冲突未选：本机后续改动先不写，等去冲突页选完
                        }
                    }
                }
                // 记下「本机内容已经对齐到哪个 head 内容」（忽略归属设备）；pendingRemote/冲突/非归属只读时不更新，
                // 以保证写回失败或崩溃后下次仍能拦住旧原件反盖远端。
                if (action != CalendarCapturePolicy.Action.SKIP_PENDING_REMOTE &&
                    action != CalendarCapturePolicy.Action.SKIP_CONFLICT &&
                    action != CalendarCapturePolicy.Action.SKIP_READONLY_NON_OWNER &&
                    action != CalendarCapturePolicy.Action.SKIP_PENDING_DELETE
                ) {
                    val afterSig = outcomeOfLocked(db, row.todoId)?.content?.let { signatureForApply(it) } ?: ""
                    if (afterSig.isNotEmpty() && row.appliedHash != afterSig) {
                        val freshRow = SyncDb.loadCalendarMaps(db).firstOrNull { it.todoId == row.todoId } ?: row
                        SyncDb.saveCalendarMap(db, freshRow.copy(appliedHash = afterSig))
                    }
                }
            }

            // 2) 新出现的系统事件（含镜像日历里用户新建的；或 eventId 变了但 originKey 还能唯一重认的）
            //    只有 head 仍是「存在」的旧记录才能按 originKey 重绑；head 已是墓碑 → 新 eventId 是全新事件，不复活旧号。
            val missingByOrigin = missingRows.filter { it.originKey.isNotBlank() }.filter {
                val o = outcomeOfLocked(db, it.todoId)
                o != null && o.content != null && !o.conflict
            }.associateBy { it.originKey }
            for (ev in candidates) {
                if (ev.eventId in ownEventIds) continue
                if (ev.eventId in mapByEventId) continue
                if (!CalendarScope.include(ev, todayStart)) continue
                val content = CalendarScope.toContent(ev, deviceId)
                if (content == null) {
                    skipped++
                    continue
                }
                val key = CalendarScope.originKey(ev)
                val missing = missingByOrigin[key]
                if (missing != null && rebound.add(missing.todoId)) {
                    val head = outcomeOfLocked(db, missing.todoId)?.content
                    if (head == null || CalendarScope.sameVisible(head, content)) {
                        // 内容与当前 head 一致（或已墓碑）：仅重绑 eventId
                    } else if (!(head.readOnly && head.ownerDevice != deviceId)) {
                        emitCalendarIfChangedLocked(db, missing.todoId, content)
                    }
                    SyncDb.saveCalendarMap(
                        db,
                        missing.copy(
                            eventId = ev.eventId, calendarId = ev.calendarId, originKey = key, readOnly = content.readOnly,
                            appliedHash = signatureForApply(content)
                        )
                    )
                    continue
                }
                val todoId = SyncIds.newId()
                SyncDb.saveCalendarMap(
                    db,
                    CalendarMapRow(
                        todoId = todoId, eventId = ev.eventId, calendarId = ev.calendarId, originKey = key,
                        ownerLocal = true, readOnly = content.readOnly, appliedHash = signatureForApply(content)
                    )
                )
                // 新方式：系统日历事项也默认不勾、不生成同步版本；等用户在编辑页勾选才纳入。
                val enabledNow = SyncPrefs.spaceDoc(app)?.metaOf(todoId)?.policy?.enabled == true
                if (enabledNow && !insertLocalCalendarVersionLocked(db, todoId, content)) failed++
            }

            // 3) 其余找不到的已映射行：按策略写墓碑（同一条墓碑只写一次；只读仅归属端可写；有未落库远端 head 时不写）
            for (row in missingRows) {
                if (row.todoId in rebound) continue
                val outcome = outcomeOfLocked(db, row.todoId) ?: continue
                if (outcome.conflict) continue
                val current = outcome.content ?: continue
                val tomb = Tombstone.of(current)
                val headSig = signatureForApply(current)
                val pendingRemote = row.appliedHash.isNotBlank() && headSig != row.appliedHash
                val action = CalendarCapturePolicy.decide(
                    localDeviceId = deviceId,
                    isReadOnlyRecord = current.readOnly,
                    ownerDevice = current.ownerDevice,
                    livePresent = false,
                    headPresent = true,
                    headConflict = false,
                    pendingRemote = pendingRemote,
                    unchanged = false
                )
                if (action == CalendarCapturePolicy.Action.EMIT_TOMBSTONE) {
                    val enabledNow = SyncPrefs.spaceDoc(app)?.metaOf(row.todoId)?.policy?.enabled == true
                    if (!enabledNow) continue // 未勾选：不在同步里，删了就是本机删了，不写墓碑
                    if (!emitCalendarIfChangedLocked(db, row.todoId, tomb)) failed++
                    val tombSig = applySignatureOfTombstone(current)
                    SyncDb.saveCalendarMap(db, row.copy(appliedHash = tombSig, readOnly = current.readOnly))
                }
            }
            db.setTransactionSuccessful()
        } catch (e: Exception) {
            Log.w(TAG, "捕捉系统日历失败：${e.javaClass.simpleName}")
            failed++
        } finally {
            try {
                db.endTransaction()
            } catch (e: Exception) {
            }
        }
        SyncPrefs.setSkippedSystemEvents(app, skipped)
        if (failed > 0) Log.w(TAG, "系统日历捕捉有 $failed 条没写成（下次触发会重试）")
        return skipped
    }

    private fun applySignatureOfTombstone(current: TodoContent): String =
        signatureForApply(Tombstone.of(current))

    private fun contentSignature(c: TodoContent): String {
        val raw = listOf(
            c.kind, c.title, c.startMillis.toString(), c.durationMinutes.toString(), c.note ?: "",
            c.repeat, c.present.toString(), c.allDay.toString(), c.location ?: "", c.rrule ?: "",
            c.durationRaw ?: "", c.readOnly.toString(), c.ownerDevice
        ).joinToString("\u0000")
        return SyncDigest.sha256Hex(raw.toByteArray(Charsets.UTF_8))
    }

    /** 「本机原件已对齐到哪个内容」的签名：忽略归属设备（远端写入后 ownerDevice 会变，但内容算已对齐）。 */
    private fun signatureForApply(c: TodoContent): String = contentSignature(c.copy(ownerDevice = ""))

    /**
     * 把合并后的系统日历结论落到本机：远端的落「同步日程」镜像，本机原件按可双向/只读边界处理。
     * 幂等：每次打开/导入/解决冲突/同步都会跑；被用户误改误删的镜像会恢复；失败进 pending 队列下次重试。
     * 返回本次仍失败的条数。
     */
    private fun reconcileCalendarLocked(): Int {
        if (SyncPrefs.scope(app) != SyncScope.ALL_CALENDAR) return 0
        if (SyncPrefs.space(app) == null) return 0
        val deviceId = SyncPrefs.deviceId(app)
        if (!SyncIds.isHexId(deviceId)) return 0
        val docNow = SyncPrefs.spaceDoc(app)
        if (!Prefs.hasCalendarPermission(app)) {
            // 没日历写权限：把有日历需求的标进 pending（可见提示），下次有权限再重试
            val db0 = repo.database()
            // B4：只按本机可见版本算；被隐藏/移出名单的事项不得进 pending 或日历。
            val ledger0 = SyncLedger(SyncVisibility.filterLocalVersions(docNow, SyncDb.loadAll(db0), deviceId))
            var pending = 0
            for (o in ledger0.outcomes()) {
                if (o.heads.none { it.content.isCalendar }) continue
                if (o.conflict) continue
                SyncDb.addPendingEvent(db0, o.todoId)
                pending++
            }
            return pending
        }
        val db = repo.database()
        // B4：对账/物化也必须只看本机当前可见的版本，否则已移出名单的旧版本会把日历镜像重新写回来。
        val ledger = SyncLedger(SyncVisibility.filterLocalVersions(docNow, SyncDb.loadAll(db), deviceId))
        val calendarOutcomes = ledger.outcomes().filter { o -> o.heads.any { it.content.isCalendar } }
        val maps = SyncDb.loadCalendarMaps(db).associateBy { it.todoId }
        val boundMirrorEvents = maps.values.filter { !it.ownerLocal && it.eventId > 0 }.map { it.eventId }.toMutableSet()
        var mirrorCalId = -1L
        var mirrorCalTried = false
        fun mirrorCal(): Long {
            if (!mirrorCalTried) {
                mirrorCalTried = true
                mirrorCalId = try {
                    calendars.ensureSyncCalendarId()
                } catch (e: Exception) {
                    -1L
                }
            }
            return mirrorCalId
        }
        var failures = 0
        for (o in calendarOutcomes) {
            // B2：冲突未选（有 base / 无 base 都一样）→ 绝不改/删任何原件与镜像；等 resolveConflict 后再来
            if (o.conflict) continue
            // 本机亲手删过的事项：系统日历类也不许被同步回来的旧内容复活。
            if (SyncPrefs.isDeletedForever(app, o.todoId)) continue
            val desired = o.content
            val row = maps[o.todoId]
            val desiredReadOnly = desired?.readOnly == true ||
                (desired == null && (row?.readOnly == true || o.heads.any { it.content.readOnly }))
            if (row == null) {
                if (desired == null) continue
                val ok = upsertMirrorLocked(db, o.todoId, null, desired, deviceId, boundMirrorEvents, ::mirrorCal)
                if (ok) SyncDb.removePendingEvent(db, o.todoId)
                else {
                    SyncDb.addPendingEvent(db, o.todoId)
                    failures++
                }
                continue
            }
            // B3：三态查询；查询不可用 ≠ 不存在 → 不写不删，标 pending 下次重试
            val lookup: CalendarRepository.EventLookup = if (row.eventId > 0) {
                try {
                    calendars.lookupExternalEvent(row.eventId)
                } catch (e: Exception) {
                    CalendarRepository.EventLookup.Unavailable
                }
            } else {
                CalendarRepository.EventLookup.Absent
            }
            if (lookup is CalendarRepository.EventLookup.Unavailable) {
                SyncDb.addPendingEvent(db, o.todoId)
                failures++
                continue
            }
            val live = (lookup as? CalendarRepository.EventLookup.Found)?.event
            val existing = live != null
            val localContent = live?.let { CalendarScope.toContent(it, deviceId) }
            val localValid = !existing || localContent != null
            val resolvedLive = SyncAccessRules.resolvedLiveReplacesLocalTombstone(o, deviceId, ledger.all())
            val action = CalendarApplyPolicy.decide(
                conflict = false,
                desiredPresent = desired != null,
                rowOwnerLocal = row.ownerLocal,
                desiredReadOnly = desiredReadOnly,
                lookupAvailable = true,
                existingLocal = existing,
                localValid = localValid,
                resolvedLiveReplacesLocalTombstone = resolvedLive
            )
            var ok = true
            when (action) {
                CalendarApplyPolicy.Action.SKIP_CONFLICT,
                CalendarApplyPolicy.Action.SKIP_READONLY,
                CalendarApplyPolicy.Action.SKIP_UNAVAILABLE -> Unit
                CalendarApplyPolicy.Action.SKIP_INVALID_LOCAL -> {
                    // B6：本机内容被改成超长/不合法（toContent==null）→ 绝不用旧值反盖；标 pending 等用户修正后再 capture
                    ok = false
                }
                CalendarApplyPolicy.Action.SKIP_MISSING -> {
                    // 本机原件/镜像已经不在了：不往用户账号/镜像里重建。
                    // 若还有没落库的可写远端 head，记成已对齐，让下一次 capture 能把「本机确实删了」写成墓碑传出去。
                    if (row.ownerLocal && desired != null && !desiredReadOnly) {
                        SyncDb.saveCalendarMap(db, row.copy(appliedHash = signatureForApply(desired)))
                    }
                }
                CalendarApplyPolicy.Action.RESTORE_ORIGINAL -> {
                    // 对端 resolve 的活版本已严格覆盖本机墓碑：本机删掉的原件按活版本重建，
                    // 不能像普通 SKIP_MISSING 那样只记 appliedHash 然后让下一轮 capture 再出墓碑。
                    val d = desired!!
                    val newEventId = if (row.calendarId > 0) {
                        try { calendars.insertSyncEvent(d, row.calendarId) } catch (e: Exception) { -1L }
                    } else -1L
                    if (newEventId > 0) {
                        SyncDb.saveCalendarMap(
                            db, row.copy(eventId = newEventId, appliedHash = signatureForApply(d))
                        )
                    } else {
                        ok = false
                    }
                }
                CalendarApplyPolicy.Action.APPLY_ORIGINAL -> {
                    val d = desired!!
                    // B5 双保险：原件现在带参会人/不确定 → 绝不写回
                    if (live?.maybeAttendees == true) {
                        ok = true
                    } else if (localContent != null && CalendarScope.sameVisible(localContent, d)) {
                        SyncDb.saveCalendarMap(db, row.copy(appliedHash = signatureForApply(d)))
                    } else {
                        ok = try {
                            calendars.updateExternalEvent(row.eventId, d)
                        } catch (e: Exception) {
                            false
                        }
                        if (ok) SyncDb.saveCalendarMap(db, row.copy(appliedHash = signatureForApply(d)))
                    }
                }
                CalendarApplyPolicy.Action.DELETE_ORIGINAL -> {
                    // 创建者本机的原件不因远端墓碑被删（域主/管理者删的是别的设备上的副本）。
                    val creator = SyncPrefs.spaceDoc(app)?.creatorOf(o.todoId) ?: ""
                    if (creator == deviceId) {
                        ok = true
                    } else {
                        ok = try {
                            calendars.deleteEvent(row.eventId)
                        } catch (e: Exception) {
                            false
                        }
                    }
                }
                CalendarApplyPolicy.Action.APPLY_MIRROR -> {
                    ok = upsertMirrorLocked(db, o.todoId, row, desired!!, deviceId, boundMirrorEvents, ::mirrorCal)
                }
                CalendarApplyPolicy.Action.DELETE_MIRROR -> {
                    ok = try {
                        calendars.deleteEvent(row.eventId)
                    } catch (e: Exception) {
                        false
                    }
                }
            }
            if (ok) SyncDb.removePendingEvent(db, o.todoId)
            else {
                SyncDb.addPendingEvent(db, o.todoId)
                failures++
            }
        }
        return failures
    }

    /**
     * 往「同步日程」写/更新镜像（B3/B6）：只写本机日历（独立 local account），绝不写用户账号、绝不写
     * 参会人/组织者、不发邀请。三态查询：查询失败不当 missing 去重复插入；本机镜像被改成不合法时不反盖。
     * 内容已经一致就不写；崩溃遗留的镜像按 exact 标题+开始+全天认回，避免重复。
     */
    private fun upsertMirrorLocked(
        db: SQLiteDatabase,
        todoId: String,
        row: CalendarMapRow?,
        desired: TodoContent,
        deviceId: String,
        boundMirrorEvents: MutableSet<Long>,
        mirrorCal: () -> Long
    ): Boolean {
        val calId = mirrorCal()
        if (calId <= 0) return false
        val existingId = row?.eventId ?: -1L
        if (existingId > 0) {
            val lk = try {
                calendars.lookupExternalEvent(existingId)
            } catch (e: Exception) {
                CalendarRepository.EventLookup.Unavailable
            }
            if (lk is CalendarRepository.EventLookup.Unavailable) return false
            val live = (lk as? CalendarRepository.EventLookup.Found)?.event
            if (live != null && live.calendarId == calId) {
                val actual = CalendarScope.toContent(live, deviceId)
                if (actual == null) return false // B6：用户本地改成超长/不合法 → 不反盖
                if (CalendarScope.sameMirrorContent(actual, desired)) {
                    if (row != null) {
                        SyncDb.saveCalendarMap(
                            db,
                            row.copy(calendarId = calId, readOnly = desired.readOnly, appliedHash = signatureForApply(desired))
                        )
                    }
                    return true
                }
                val updated = try {
                    calendars.updateSyncEvent(existingId, desired, calId)
                } catch (e: Exception) {
                    false
                }
                if (updated) {
                    if (row != null) {
                        SyncDb.saveCalendarMap(
                            db,
                            row.copy(calendarId = calId, readOnly = desired.readOnly, appliedHash = signatureForApply(desired))
                        )
                    }
                    return true
                }
                // 更新失败再查一次三态：只有确认事件没了才重建，否则不盲插（不重复）
                val again = try {
                    calendars.lookupExternalEvent(existingId)
                } catch (e: Exception) {
                    CalendarRepository.EventLookup.Unavailable
                }
                if (again !is CalendarRepository.EventLookup.Absent) return false
            }
        }
        // 崩溃恢复：镜像日历里已有 exact 匹配且没绑给别的同步号
        var targetId = -1L
        try {
            val found = calendars.findSyncEvent(calId, desired.title, desired.startMillis, desired.allDay)
            if (found != null && found > 0 && found !in boundMirrorEvents) targetId = found
        } catch (e: Exception) {
        }
        if (targetId < 0) {
            targetId = try {
                calendars.insertSyncEvent(desired, calId)
            } catch (e: Exception) {
                -1L
            }
        }
        if (targetId <= 0) return false
        boundMirrorEvents.add(targetId)
        if (existingId > 0 && existingId != targetId) boundMirrorEvents.remove(existingId)
        SyncDb.saveCalendarMap(
            db,
            CalendarMapRow(
                todoId = todoId, eventId = targetId, calendarId = calId, originKey = row?.originKey ?: "",
                ownerLocal = false, readOnly = desired.readOnly, appliedHash = signatureForApply(desired)
            )
        )
        return true
    }

    // ---------------- 小工具 ----------------

    private fun contentOf(row: LocalTodo): TodoContent =
        TodoContent(
            row.title, row.startMillis, row.durationMinutes, row.note, row.repeat.name, true,
            allDay = row.allDay
        ).normalized()

    private fun toSpec(c: TodoContent): TodoSpec = TodoSpec(
        title = c.title,
        startMillis = c.startMillis,
        durationMinutes = c.durationMinutes,
        note = c.note,
        repeat = RepeatRule.values().firstOrNull { it.name == c.repeat } ?: RepeatRule.NONE,
        allDay = c.allDay
    )

    /** 冲突数缓存（设置页摘要读它，主线程不再全表读 5 万版本）。 */
    private fun refreshSummaryCacheLocked() {
        try {
            // B4：摘要里的冲突数也只算本机可见的版本（与冲突页/同步页一致）。
            val doc = SyncPrefs.spaceDoc(app)
            val deviceId = SyncPrefs.deviceId(app)
            val versions = SyncVisibility.filterLocalVersions(doc, SyncDb.loadAll(repo.database()), deviceId)
            SyncPrefs.setCachedConflictCount(app, SyncLedger(versions).conflicts().size)
        } catch (e: Exception) {
            Log.w(TAG, "刷新同步摘要失败：${e.javaClass.simpleName}")
        }
    }

    companion object {
        private const val TAG = "SyncEngine"

        /** 设置页那一行状态摘要：只读 SharedPreferences 缓存，不扫版本表（M4）。 */
        fun summaryText(context: Context): String {
            val space = SyncPrefs.space(context)
            if (space == null) {
                return "未开启（默认关闭）。每条事项单独勾选是否同步（默认不勾）；不勾 = 仅本机。已勾的 Bellnote 待办和系统日历事项按「发给谁」的名单加密经 ntfy 中转；不同步日历账号、设置、AI Key、ntfy 收件设置和日志。"
            }
            val conflicts = SyncPrefs.cachedConflictCount(context)
            val skipped = SyncPrefs.bootstrapSkipped(context)
            val doc = SyncPrefs.spaceDoc(context)
            val lines = StringBuilder("已开启 · ")
            lines.append("「").append(doc?.name ?: "我的空间").append("」 · 我的角色：")
            lines.append(doc?.roleOf(SyncPrefs.deviceId(context))?.label ?: "待分配")
            if (doc?.legacyClaim == true) lines.append("（老空间迁移中）")
            lines.append(" · 联网同步（端到端加密，经 ntfy 专用主题中转）")
            lines.append("\n规则：每条事项在编辑页勾选是否同步（默认不勾）；不勾只留本机。勾上后可选发给全部设备或指定设备。")
            if (conflicts > 0) lines.append("\n冲突待处理 $conflicts 条，点开去选")
            if (skipped > 0) lines.append("\n有 $skipped 条旧待办数据不合法，没纳入同步（点开看处理办法）")
            val skippedSys = SyncPrefs.skippedSystemEvents(context)
            if (skippedSys > 0) lines.append("\n有 $skippedSys 条系统日程超长/不合法，这次跳过了")
            if (SyncPrefs.calendarUnavailable(context)) lines.append("\n系统日历/参会人暂时读不到：本轮没有把读不到当删除，下次自动重试")
            return lines.toString()
        }

        /** 把错误 code 翻成人话（不带任何正文/钥匙）。 */
        fun userMessage(code: String): String = when (code) {
            "bad-magic", "bad-version", "bad-header", "bad-length" ->
                "这不是这个版本的 Bellnote 能识别的同步包（魔数/版本不对）"
            "bad-key-or-tampered", "decrypt-failed" ->
                "打不开：钥匙不对，或者同步包被改过 / 坏了"
            "truncated" -> "文件不完整（被截断了）"
            "too-large", "too-many-versions" ->
                "同步包太大了（超过大小/版本数上限）。可以停用同步后重新新建空间来清掉旧版本历史；本机待办不会丢"
            "too-large-network" ->
                "同步包太大（联网上限 64KB），请用离线同步包；本机数据不会丢"
            "scope-mismatch" ->
                "这个空间是「仅 Bellnote」范围，包里却带了系统日历记录，已拒绝（没有改动本机数据）"
            "bad-kind", "bad-owner", "bad-location", "bad-rrule", "bad-duration-raw", "bad-scope" ->
                "同步包里的记录类型/系统日程字段不合法，已拒绝（没有改动本机数据）"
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
            "preview-stale" -> "预览之后本机数据又变了，这次没有导入；请重新选一次同步包预览后再确认"
            "conflict-pending" -> "这条待办有同步冲突还没选，先用「跨设备同步 → 处理冲突」选一个版本"
            "invalid-content" -> "这条待办的数据不合法，同步版本没写成（本机账本已回滚）"
            "version-write-failed", "version-read-failed" -> "同步版本写入失败（本机账本已回滚，请重试）"
            "sync-not-ready" -> "同步还没准备好（缺设备号），请停用后重新新建 / 加入同步空间"
            "bad-choice" -> "选中的版本已经不在当前冲突里，请返回后重新选"
            "bad-space-name" -> "空间名要 1～20 个字，不能为空或含控制字符"
            "bad-device-name" -> "设备名要 1～24 个字，不能为空或含控制字符"
            "bad-space-doc" -> "同步包里的空间设置不合法，已拒绝（没有改动本机数据）"
            "no-permission" -> "这条事项是别的设备创建的：成员只能改自己创建的事项；需要修改请联系域主或管理者"
            "pending-role" -> "已加入空间、等域主分配角色后才能查看和编辑事项"
            "not-owner" -> "只有域主能做这个操作"
            "must-transfer" -> "域主必须先转让域主才能退出 / 被移出；可以先转让再试"
            "owner-must-transfer" -> "域主必须先转让域主才能退出；只剩这一台时可以停用同步"
            "use-transfer" -> "域主只能通过「转让域主」换人，不能直接分配"
            "transfer-failed" -> "转让失败：只能转给已分配角色的设备"
            "not-same-space" -> "这个配对码不是当前空间的；要换空间请先停用再重新加入"
            "code-not-newer" -> "这个配对码不是换锁后的新码；请向域主要最新的配对码"
            "bad-device" -> "设备不在当前空间名单里"
            else -> "同步包验证失败（$code），没有改动本机数据"
        }
    }
}

/** 打开 App / 回首页时在后台触发幂等恢复（不阻塞主线程）。 */
object SyncRecovery {
    fun schedule(context: Context) {
        val app = context.applicationContext
        if (!SyncPrefs.isEnabled(app)) return
        SyncOps.run {
            try {
                SyncEngine(app).recoverAll()
            } catch (e: Exception) {
                Log.w("SyncRecovery", "recover failed: ${e.javaClass.simpleName}")
            }
        }
    }
}
