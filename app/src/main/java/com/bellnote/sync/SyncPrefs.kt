package com.bellnote.sync

import android.content.Context
import android.content.SharedPreferences

/**
 * 同步的本地配置（独立 SharedPreferences 文件，应用私有目录）。
 * 停用同步 = 清空这个文件 + 删除 sync_versions 表；账本表 todos 与系统日历一概不动。
 *
 * 主钥匙只存在这里（本机），不进日志、不进诊断包、不进回执。
 */
object SyncPrefs {
    private const val FILE = "bellnote_sync"
    private const val KEY_ENABLED = "enabled"
    private const val KEY_SERVER = "server"
    private const val KEY_SPACE = "space_id"
    private const val KEY_TOPIC = "sync_topic"
    private const val KEY_KEY = "key_b64"
    private const val KEY_DEVICE = "device_id"
    private const val KEY_NEXT_SEQ = "next_seq"
    private const val KEY_LAST_RESULT = "last_result"
    private const val KEY_LAST_RESULT_AT = "last_result_at"
    private const val KEY_CACHED_CONFLICTS = "cached_conflicts"
    private const val KEY_BOOTSTRAP_SKIPPED = "bootstrap_skipped"
    private const val KEY_PUBLISHED_DIGEST = "published_digest"
    private const val KEY_LAST_PUBLISHED_AT = "last_published_at"
    private const val KEY_LAST_FETCH_SECONDS = "last_fetch_seconds"
    private const val KEY_SEEN_SNAPSHOTS = "seen_snapshots"
    private const val KEY_BACKFILL_PENDING = "backfill_pending"
    private const val KEY_LAST_NET_SUCCESS_AT = "net_last_success_at"
    private const val KEY_LAST_NET_ERROR_AT = "net_last_error_at"
    private const val KEY_LAST_NET_ERROR = "net_last_error"
    private const val KEY_LAST_NET_SUMMARY = "net_last_summary"
    private const val KEY_SCOPE = "scope"
    private const val KEY_SKIPPED_SYSTEM_EVENTS = "skipped_system_events"
    private const val KEY_CALENDAR_UNAVAILABLE = "calendar_read_unavailable"
    private const val KEY_SPACE_DOC = "space_doc"
    private const val KEY_DEVICE_NAME = "device_name"
    private const val KEY_SPACE_NAME = "space_name"
    private const val KEY_OWNER = "owner_device"
    private const val KEY_EPOCH = "space_epoch"
    private const val KEY_SPACE_REV = "space_revision"
    private const val KEY_LEGACY_MIGRATED = "legacy_migrated_v1"

    private fun sp(context: Context): SharedPreferences =
        context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE)

    fun isEnabled(context: Context): Boolean = sp(context).getBoolean(KEY_ENABLED, false)

    /** 已开启且配置完整时返回空间；否则 null。B1：返回的 SyncSpace 必须带上已存的 scope。 */
    fun space(context: Context): SyncSpace? {
        val s = sp(context)
        if (!s.getBoolean(KEY_ENABLED, false)) return null
        return SyncSpaceStore.restore(
            server = s.getString(KEY_SERVER, ""),
            spaceId = s.getString(KEY_SPACE, ""),
            topic = s.getString(KEY_TOPIC, ""),
            keyBase64 = s.getString(KEY_KEY, ""),
            scopeWire = s.getString(KEY_SCOPE, null)
        )?.copy(
            spaceName = s.getString(KEY_SPACE_NAME, null),
            ownerDevice = s.getString(KEY_OWNER, "") ?: "",
            epoch = s.getInt(KEY_EPOCH, 0),
            revision = s.getLong(KEY_SPACE_REV, 0L)
        )
    }

    /** 空间文档（设备/角色/每条事项同步设置）；没迁移过或停用后为 null。 */
    fun spaceDoc(context: Context): SpaceDoc? = SpaceDocCodec.decode(sp(context).getString(KEY_SPACE_DOC, null))

    fun saveSpaceDoc(context: Context, doc: SpaceDoc?) {
        val e = sp(context).edit()
        if (doc == null) e.remove(KEY_SPACE_DOC) else {
            e.putString(KEY_SPACE_DOC, SpaceDocCodec.encode(doc))
            e.putString(KEY_SPACE_NAME, doc.name)
            e.putString(KEY_OWNER, doc.ownerDevice)
            e.putInt(KEY_EPOCH, doc.epoch)
        }
        e.apply()
    }

    /** 只更新空间名的拷贝字段（不碰游标/摘要/钥匙）。 */
    fun updateSpaceMeta(context: Context, name: String?, owner: String, epoch: Int, revision: Long = 0L) {
        sp(context).edit()
            .putString(KEY_SPACE_NAME, name)
            .putString(KEY_OWNER, owner)
            .putInt(KEY_EPOCH, epoch)
            .putLong(KEY_SPACE_REV, revision)
            .apply()
    }

    fun deviceName(context: Context): String = sp(context).getString(KEY_DEVICE_NAME, "") ?: ""
    fun setDeviceName(context: Context, name: String) {
        sp(context).edit().putString(KEY_DEVICE_NAME, name).apply()
    }

    private const val KEY_DELETED_FOREVER = "deleted_forever"

    /**
     * 本机亲手删过的事项：同步再收到「还活着」的内容也不许它复活。
     * 删除是最终的（只有用户自己重新新建才会有新 todoId）；冲突页明确选了活着的那版时才解除。
     */
    fun markDeletedForever(context: Context, todoId: String) {
        if (todoId.isBlank()) return
        val cur = sp(context).getStringSet(KEY_DELETED_FOREVER, emptySet()) ?: emptySet()
        if (todoId in cur) return
        sp(context).edit().putStringSet(KEY_DELETED_FOREVER, HashSet(cur) + todoId).apply()
    }

    fun isDeletedForever(context: Context, todoId: String): Boolean =
        sp(context).getStringSet(KEY_DELETED_FOREVER, emptySet())?.contains(todoId) == true

    fun unmarkDeletedForever(context: Context, todoId: String) {
        val cur = sp(context).getStringSet(KEY_DELETED_FOREVER, emptySet()) ?: return
        if (todoId !in cur) return
        sp(context).edit().putStringSet(KEY_DELETED_FOREVER, cur - todoId).apply()
    }


    fun deviceId(context: Context): String = sp(context).getString(KEY_DEVICE, "") ?: ""

    /** 当前同步范围；没存过（含旧空间）= 仅 Bellnote。 */
    fun scope(context: Context): SyncScope =
        SyncScope.fromWire(sp(context).getString(KEY_SCOPE, null)) ?: SyncScope.BELLNOTE

    /** 最近一次系统日历扫描里因字段超长/不合法而跳过的条数（界面可见提示）。 */
    fun skippedSystemEvents(context: Context): Int = sp(context).getInt(KEY_SKIPPED_SYSTEM_EVENTS, 0)
    fun setSkippedSystemEvents(context: Context, count: Int) {
        sp(context).edit().putInt(KEY_SKIPPED_SYSTEM_EVENTS, count).apply()
    }

    /** 最近一次系统日历扫描是否因查询失败/无权限/参会人查不到而整轮保守跳过（界面可见，下次成功清除）。 */
    fun calendarUnavailable(context: Context): Boolean = sp(context).getBoolean(KEY_CALENDAR_UNAVAILABLE, false)
    fun setCalendarUnavailable(context: Context, unavailable: Boolean) {
        sp(context).edit().putBoolean(KEY_CALENDAR_UNAVAILABLE, unavailable).apply()
    }

    /** 每生成一个版本取一个全新的、本设备单调递增的序号。用 commit 保证落盘后才返回。 */
    @Synchronized
    fun allocateSeq(context: Context): Long {
        val s = sp(context)
        val next = s.getLong(KEY_NEXT_SEQ, 0L) + 1L
        s.edit().putLong(KEY_NEXT_SEQ, next).commit()
        return next
    }

    /** 新建 / 加入后覆盖整套配置（旧空间的东西全部清掉）。 */
    fun saveNewSpace(context: Context, space: SyncSpace, deviceId: String) {
        sp(context).edit().clear()
            .putBoolean(KEY_ENABLED, true)
            .putString(KEY_SERVER, space.server)
            .putString(KEY_SPACE, space.spaceId)
            .putString(KEY_TOPIC, space.topic)
            .putString(KEY_KEY, space.keyBase64)
            .putString(KEY_SCOPE, space.scope.wire)
            .putString(KEY_DEVICE, deviceId)
            .putLong(KEY_NEXT_SEQ, 0L)
            .putString(KEY_SPACE_NAME, space.spaceName)
            .putString(KEY_OWNER, space.ownerDevice)
            .putInt(KEY_EPOCH, space.epoch)
            .putLong(KEY_SPACE_REV, space.revision)
            .apply()
    }

    /**
     * 换锁 / 重新配对：只替换钥匙、主题与空间名/域主/代数，并清掉联网游标/已发布摘要；
     * 设备号、序号、空间文档、本机待办与版本全部保留（换锁不换家）。
     */
    fun saveRotatedSpace(context: Context, space: SyncSpace) {
        sp(context).edit()
            .putString(KEY_SERVER, space.server)
            .putString(KEY_SPACE, space.spaceId)
            .putString(KEY_TOPIC, space.topic)
            .putString(KEY_KEY, space.keyBase64)
            .putString(KEY_SCOPE, space.scope.wire)
            .putString(KEY_SPACE_NAME, space.spaceName)
            .putString(KEY_OWNER, space.ownerDevice)
            .putInt(KEY_EPOCH, space.epoch)
            .putLong(KEY_SPACE_REV, space.revision)
            .remove(KEY_PUBLISHED_DIGEST)
            .remove(KEY_LAST_PUBLISHED_AT)
            .remove(KEY_LAST_FETCH_SECONDS)
            .remove(KEY_SEEN_SNAPSHOTS)
            .remove(KEY_BACKFILL_PENDING)
            .remove(KEY_LAST_NET_SUMMARY)
            .remove(KEY_LAST_NET_ERROR)
            .remove(KEY_LAST_NET_ERROR_AT)
            .apply()
    }

    fun clear(context: Context) {
        sp(context).edit().clear().apply()
    }

    fun lastResult(context: Context): String = sp(context).getString(KEY_LAST_RESULT, "") ?: ""
    fun lastResultAt(context: Context): Long = sp(context).getLong(KEY_LAST_RESULT_AT, 0L)

    // ---------------- 联网中转的状态（停用随整个文件清掉） ----------------

    fun publishedDigest(context: Context): String = sp(context).getString(KEY_PUBLISHED_DIGEST, "") ?: ""
    fun setPublishedDigest(context: Context, digest: String) {
        sp(context).edit().putString(KEY_PUBLISHED_DIGEST, digest).apply()
    }

    fun lastPublishedAt(context: Context): Long = sp(context).getLong(KEY_LAST_PUBLISHED_AT, 0L)
    fun setLastPublishedAt(context: Context, at: Long) {
        sp(context).edit().putLong(KEY_LAST_PUBLISHED_AT, at).apply()
    }

    /** 已见过的最大 ntfy 服务器消息时间（秒）；0 = 还没拉过，下次用 since=all。 */
    fun lastFetchSeconds(context: Context): Long = sp(context).getLong(KEY_LAST_FETCH_SECONDS, 0L)
    fun setLastFetchSeconds(context: Context, seconds: Long) {
        sp(context).edit().putLong(KEY_LAST_FETCH_SECONDS, seconds).apply()
    }

    fun seenSnapshotIds(context: Context): Set<String> {
        val raw = sp(context).getString(KEY_SEEN_SNAPSHOTS, "") ?: ""
        if (raw.isBlank()) return emptySet()
        return raw.split(',').filter { it.isNotBlank() }.toSet()
    }

    fun setSeenSnapshotIds(context: Context, ids: Collection<String>) {
        sp(context).edit().putString(KEY_SEEN_SNAPSHOTS, ids.joinToString(",")).apply()
    }

    fun backfillPending(context: Context): Boolean = sp(context).getBoolean(KEY_BACKFILL_PENDING, false)
    fun setBackfillPending(context: Context, pending: Boolean) {
        sp(context).edit().putBoolean(KEY_BACKFILL_PENDING, pending).apply()
    }

    fun lastNetSuccessAt(context: Context): Long = sp(context).getLong(KEY_LAST_NET_SUCCESS_AT, 0L)
    fun setLastNetSuccessAt(context: Context, at: Long) {
        sp(context).edit().putLong(KEY_LAST_NET_SUCCESS_AT, at).apply()
    }

    fun lastNetError(context: Context): String = sp(context).getString(KEY_LAST_NET_ERROR, "") ?: ""
    fun setLastNetError(context: Context, error: String) {
        sp(context).edit().putString(KEY_LAST_NET_ERROR, error).apply()
    }

    fun lastNetErrorAt(context: Context): Long = sp(context).getLong(KEY_LAST_NET_ERROR_AT, 0L)
    fun setLastNetErrorAt(context: Context, at: Long) {
        sp(context).edit().putLong(KEY_LAST_NET_ERROR_AT, at).apply()
    }

    fun lastNetSummary(context: Context): String = sp(context).getString(KEY_LAST_NET_SUMMARY, "") ?: ""
    fun setLastNetSummary(context: Context, summary: String) {
        sp(context).edit().putString(KEY_LAST_NET_SUMMARY, summary).apply()
    }

    /** 冲突数缓存：给设置页摘要用，避免主线程每次把 5 万条版本全表读出来算（M4）。 */
    fun cachedConflictCount(context: Context): Int = sp(context).getInt(KEY_CACHED_CONFLICTS, 0)
    fun setCachedConflictCount(context: Context, count: Int) {
        sp(context).edit().putInt(KEY_CACHED_CONFLICTS, count).apply()
    }

    /** bootstrap 时因为字段不合法被跳过的旧待办条数（M5：要在状态里可见）。 */
    fun bootstrapSkipped(context: Context): Int = sp(context).getInt(KEY_BOOTSTRAP_SKIPPED, 0)
    fun setBootstrapSkipped(context: Context, count: Int) {
        sp(context).edit().putInt(KEY_BOOTSTRAP_SKIPPED, count).apply()
    }

    fun setLastResult(context: Context, text: String) {
        sp(context).edit()
            .putString(KEY_LAST_RESULT, text)
            .putLong(KEY_LAST_RESULT_AT, System.currentTimeMillis())
            .apply()
    }
}
