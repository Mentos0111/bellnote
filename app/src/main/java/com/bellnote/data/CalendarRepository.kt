package com.bellnote.data

import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.provider.CalendarContract
import android.provider.CalendarContract.Calendars
import android.provider.CalendarContract.Events
import android.provider.CalendarContract.Reminders
import android.util.Log
import java.util.TimeZone

/**
 * 日历读写：写入事件 + 双提醒，并按标记查询本 App 创建的事件。
 * 标记：ORGANIZER = "bellnote@local"，同时在 DESCRIPTION 里带 "[bellnote]"
 *（部分厂商日历会拒绝写 ORGANIZER，所以描述里的标记是兜底，查询时两者都认；
 *  改名前的旧标记 "[ntfy-calendar-app]" / "ntfy-calendar-app@local" 也一起认，保证老事件不丢）。
 */
class CalendarRepository(private val context: Context) {

    data class CalendarInfo(
        val id: Long,
        val displayName: String,
        val accountName: String,
        val isPrimary: Boolean
    )

    fun listCalendars(): List<CalendarInfo> {
        val result = mutableListOf<CalendarInfo>()
        val projection = arrayOf(
            Calendars._ID,
            Calendars.CALENDAR_DISPLAY_NAME,
            Calendars.ACCOUNT_NAME,
            Calendars.IS_PRIMARY,
            Calendars.CALENDAR_ACCESS_LEVEL
        )
        try {
            context.contentResolver.query(Calendars.CONTENT_URI, projection, null, null, null)?.use { cursor ->
                val idIdx = cursor.getColumnIndex(Calendars._ID)
                val nameIdx = cursor.getColumnIndex(Calendars.CALENDAR_DISPLAY_NAME)
                val accountIdx = cursor.getColumnIndex(Calendars.ACCOUNT_NAME)
                val primaryIdx = cursor.getColumnIndex(Calendars.IS_PRIMARY)
                val accessIdx = cursor.getColumnIndex(Calendars.CALENDAR_ACCESS_LEVEL)
                while (cursor.moveToNext()) {
                    val access = if (accessIdx >= 0) cursor.getInt(accessIdx) else Calendars.CAL_ACCESS_OWNER
                    if (access < Calendars.CAL_ACCESS_CONTRIBUTOR) continue
                    val id = if (idIdx >= 0) cursor.getLong(idIdx) else continue
                    result.add(
                        CalendarInfo(
                            id = id,
                            displayName = if (nameIdx >= 0) cursor.getString(nameIdx).orEmpty() else "日历",
                            accountName = if (accountIdx >= 0) cursor.getString(accountIdx).orEmpty() else "",
                            isPrimary = primaryIdx >= 0 && cursor.getInt(primaryIdx) == 1
                        )
                    )
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "读取日历列表失败", e)
        }
        return result
    }

    /** 设置里选过的日历优先；没选过或已失效就退回主日历 / 第一个可写日历。 */
    fun defaultCalendarId(): Long {
        // 只给写入权限时查不了日历列表：先用缓存 id，没有就建一本本地日历并把 id 记下来
        // （不能每次去建，否则每发一条通知就多出一本「待办」日历）
        if (!Prefs.hasCalendarReadPermission(context)) {
            val cached = Prefs.calendarId(context)
            if (cached > 0) return cached
            val created = createLocalCalendar()
            if (created > 0) Prefs.setCalendarId(context, created)
            return created
        }
        var all = listCalendars()
        if (all.isEmpty()) {
            // 手机上没有任何可写日历（无 GMS / 没建过本地日历）时，自建一本
            val created = createLocalCalendar()
            if (created > 0) all = listCalendars()
        }
        if (all.isEmpty()) return -1L
        val saved = Prefs.calendarId(context)
        if (all.any { it.id == saved }) return saved
        val picked = all.firstOrNull { it.isPrimary } ?: all.first()
        Prefs.setCalendarId(context, picked.id)
        return picked.id
    }

    /**
     * 自建一本「本地日历」：以 sync adapter 身份写 Calendars 表，账户类型用 ACCOUNT_TYPE_LOCAL。
     * 返回日历 id；-1 表示被系统拒绝，-2 表示没日历权限。已存在同名账户时直接返回其 id。
     */
    fun createLocalCalendar(displayName: String = "待办"): Long {
        if (!Prefs.hasCalendarPermission(context)) return -2L
        listCalendars().firstOrNull {
            it.accountName == ACCOUNT_NAME || it.accountName == LEGACY_ACCOUNT_NAME
        }?.let { return it.id }

        val insertUri = Calendars.CONTENT_URI.buildUpon()
            .appendQueryParameter(CalendarContract.CALLER_IS_SYNCADAPTER, "true")
            .appendQueryParameter(Calendars.ACCOUNT_NAME, ACCOUNT_NAME)
            .appendQueryParameter(Calendars.ACCOUNT_TYPE, CalendarContract.ACCOUNT_TYPE_LOCAL)
            .build()

        val values = ContentValues().apply {
            put(Calendars.ACCOUNT_NAME, ACCOUNT_NAME)
            put(Calendars.ACCOUNT_TYPE, CalendarContract.ACCOUNT_TYPE_LOCAL)
            put(Calendars.NAME, displayName)
            put(Calendars.CALENDAR_DISPLAY_NAME, displayName)
            put(Calendars.CALENDAR_COLOR, 0xFF1F2321.toInt())
            put(Calendars.CALENDAR_ACCESS_LEVEL, Calendars.CAL_ACCESS_OWNER)
            put(Calendars.OWNER_ACCOUNT, ACCOUNT_NAME)
            put(Calendars.VISIBLE, 1)
            put(Calendars.SYNC_EVENTS, 1)
            put(Calendars.CALENDAR_TIME_ZONE, TimeZone.getDefault().id)
        }
        return try {
            context.contentResolver.insert(insertUri, values)?.let { ContentUris.parseId(it) } ?: -1L
        } catch (e: Exception) {
            Log.w(TAG, "创建本地日历失败", e)
            -1L
        }
    }

    fun insertEvent(spec: TodoSpec, calendarId: Long): Long {
        // 同标题+同开始时间已经存在就不重复写：ntfy 重发、用户连点保存都不该多出一条。
        // M1：但绝不能把「已经绑在另一条活跃账本行上」的 eventId 拿来绑新行
        // （同步后不同 todoId 可以有同标题同时间的待办）；这种情况改成新插一条。
        val bound = try {
            TodoStore(context).activeEventIds()
        } catch (e: Exception) {
            emptySet()
        }
        val duplicate = findOwnEvents(spec.title, spec.startMillis)
            .firstOrNull { it.startMillis == spec.startMillis && it.id !in bound }
        if (duplicate != null) {
            Log.i(TAG, "同类待办已存在 eventId=${duplicate.id}，跳过重复写入")
            return duplicate.id
        }
        return insertEventFresh(spec, calendarId)
    }

    /** 不查重、直接新插一条（同步的日历队列用它，保证不复用别人的 eventId）。 */
    fun insertEventFresh(spec: TodoSpec, calendarId: Long): Long {
        val id = insertWithFallback(spec, calendarId)
        if (id > 0) addReminders(id, Prefs.remindMinutes(context))
        return id
    }

    fun updateEvent(eventId: Long, spec: TodoSpec, calendarId: Long): Boolean {
        val uri = ContentUris.withAppendedId(Events.CONTENT_URI, eventId)
        // 保留系统日历里原有的完整 RRULE：原频率与本次 spec 相同且仍重复时写回原文，
        // 不把外部 App 的 BYDAY/INTERVAL/UNTIL 等缩成只有频率；频率变了/改不重复/读不到则照旧写新值或清空。
        // 所有走 updateEvent 的入口（编辑保存、对账修复、纳入后的对账、同步落账/重试）都受这层保护。
        val existingRrule = readRrule(eventId)
        val rruleToWrite = RepeatRule.rruleForUpdate(existingRrule, spec.repeat)
        val withAll = eventValuesForUpdate(spec, calendarId, rruleToWrite).apply {
            put(Events.ORGANIZER, ORGANIZER)
        }
        val ok = try {
            context.contentResolver.update(uri, withAll, null, null) > 0
        } catch (e: Exception) {
            Log.w(TAG, "更新（带 ORGANIZER）失败，降级重试", e)
            try {
                // 降级重试也必须写决策结果，否则这里会退回只写频率、把原 RRULE 抹掉
                context.contentResolver.update(uri, eventValuesForUpdate(spec, calendarId, rruleToWrite), null, null) > 0
            } catch (e2: Exception) {
                Log.w(TAG, "更新失败", e2)
                false
            }
        }
        if (ok) {
            clearReminders(eventId)
            addReminders(eventId, Prefs.remindMinutes(context))
        }
        return ok
    }

    /** 只读查询事件当前的 RRULE 原文；读不到/出错返回 null（更新按旧逻辑写新值，不更糟）。 */
    private fun readRrule(eventId: Long): String? = try {
        context.contentResolver.query(
            ContentUris.withAppendedId(Events.CONTENT_URI, eventId),
            arrayOf(Events.RRULE), null, null, null
        )?.use { cursor ->
            if (!cursor.moveToFirst()) return@use null
            val idx = cursor.getColumnIndex(Events.RRULE)
            if (idx >= 0 && !cursor.isNull(idx)) cursor.getString(idx) else null
        }
    } catch (e: Exception) {
        Log.w(TAG, "读取原重复规则失败", e)
        null
    }

    fun deleteEvent(eventId: Long): Boolean = try {
        context.contentResolver.delete(
            ContentUris.withAppendedId(Events.CONTENT_URI, eventId), null, null
        ) > 0
    } catch (e: Exception) {
        Log.w(TAG, "删除失败", e)
        false
    }

    fun loadEvent(eventId: Long): TodoItem? {
        val projection = arrayOf(
            Events._ID, Events.TITLE, Events.DTSTART, Events.DTEND,
            Events.DURATION, Events.RRULE, Events.DESCRIPTION, Events.CALENDAR_ID,
            Events.ALL_DAY
        )
        return try {
            context.contentResolver.query(
                ContentUris.withAppendedId(Events.CONTENT_URI, eventId),
                projection, null, null, null
            )?.use { cursor ->
                if (!cursor.moveToFirst()) return null
                val start = if (cursor.getColumnIndex(Events.DTSTART) >= 0) cursor.getLong(cursor.getColumnIndex(Events.DTSTART)) else 0L
                val end = if (cursor.getColumnIndex(Events.DTEND) >= 0 && !cursor.isNull(cursor.getColumnIndex(Events.DTEND))) {
                    cursor.getLong(cursor.getColumnIndex(Events.DTEND))
                } else 0L
                val durationCol = cursor.getColumnIndex(Events.DURATION)
                val rruleCol = cursor.getColumnIndex(Events.RRULE)
                val descriptionCol = cursor.getColumnIndex(Events.DESCRIPTION)
                val rrule = if (rruleCol >= 0) cursor.getString(rruleCol) else null
                val rawDur = if (durationCol >= 0 && !cursor.isNull(durationCol)) cursor.getString(durationCol) else null
                val duration = EventDuration.fromFields(start, end, rrule, rawDur)
                val itemAllDay = cursor.getColumnIndex(Events.ALL_DAY).let {
                    it >= 0 && !cursor.isNull(it) && cursor.getInt(it) == 1
                }
                TodoItem(
                    id = eventId,
                    title = cursor.getString(cursor.getColumnIndex(Events.TITLE)).orEmpty(),
                    startMillis = if (itemAllDay) AllDayDates.utcStart(start) else start,
                    durationMinutes = duration,
                    note = stripDescription(descriptionCol.let { if (it >= 0) cursor.getString(it) else null }),
                    repeat = RepeatRule.fromRaw(rrule),
                    calendarId = if (cursor.getColumnIndex(Events.CALENDAR_ID) >= 0) cursor.getLong(cursor.getColumnIndex(Events.CALENDAR_ID)) else -1L,
                    allDay = itemAllDay
                )
            }
        } catch (e: Exception) {
            Log.w(TAG, "读取单条事件失败", e)
            null
        }
    }

    /**
     * 按标题（可再按时间）找本 App 写过的事件，供「发 ntfy 删除」用。
     * 时间按 ±[DeleteWindow.WINDOW_MS] 命中，不再按「同一天」——
     * 否则删一节课会连带删掉当天同名但不同时段的另一节。
     */
    fun findOwnEvents(title: String?, timeMillis: Long?): List<TodoItem> {
        val all = queryOwnEvents()
        if (title.isNullOrBlank() && timeMillis == null) return emptyList()
        val wanted = title?.trim().orEmpty()
        return all.filter { item ->
            val titleOk = wanted.isEmpty() || TitleKey.same(item.title, wanted)
            titleOk && DeleteWindow.matches(item.startMillis, timeMillis)
        }
    }

    /** 查询本 App 创建的事件；calendarId 传 null 表示所有日历。 */
    fun queryOwnEvents(calendarId: Long? = null): List<TodoItem> {
        val projection = arrayOf(
            Events._ID, Events.TITLE, Events.DTSTART, Events.DTEND,
            Events.DURATION, Events.RRULE, Events.DESCRIPTION, Events.CALENDAR_ID,
            Events.ALL_DAY
        )
        val items = mutableListOf<TodoItem>()
        try {
            val args = mutableListOf<String>()
            val selection = StringBuilder(
                "(${Events.DESCRIPTION} LIKE ? OR ${Events.ORGANIZER} = ?" +
                    " OR ${Events.DESCRIPTION} LIKE ? OR ${Events.ORGANIZER} = ?)"
            )
            args.add("%$MARKER%")
            args.add(ORGANIZER)
            args.add("%$LEGACY_MARKER%")
            args.add(LEGACY_ORGANIZER)
            if (calendarId != null && calendarId > 0) {
                selection.append(" AND ${Events.CALENDAR_ID} = ?")
                args.add(calendarId.toString())
            }
            context.contentResolver.query(
                Events.CONTENT_URI, projection, selection.toString(), args.toTypedArray(),
                "${Events.DTSTART} ASC"
            )?.use { cursor ->
                collect(cursor, items)
            }
        } catch (e: Exception) {
            Log.w(TAG, "带 ORGANIZER 条件查询失败，仅按描述标记重试", e)
            items.clear()
            try {
                val selection = "${Events.DESCRIPTION} LIKE ? OR ${Events.DESCRIPTION} LIKE ?"
                context.contentResolver.query(
                    Events.CONTENT_URI, projection, selection,
                    arrayOf("%$MARKER%", "%$LEGACY_MARKER%"),
                    "${Events.DTSTART} ASC"
                )?.use { cursor -> collect(cursor, items) }
            } catch (e2: Exception) {
                Log.w(TAG, "查询待办列表失败", e2)
            }
        }
        return items
    }

    /**
     * 「Bellnote 管理的待办」= own 事件 ∪ 活跃账本 eventId 对应的事件（如「全部日程」里纳入管理的）。
     * 不改外部事件本身，只是把它们读回来；单个 eventId 取不到/抛异常只跳过那一条。
     */
    fun queryManagedEvents(ledgerEventIds: Set<Long>): List<TodoItem> =
        mergeManaged(queryOwnEvents(), ledgerEventIds) { id -> loadEvent(id) }

    /**
     * 首页组合查询：上一轮 managed（自己建的 + 已纳入的，**不受时间范围限制**）
     * ∪ 范围内全部可写日历事件（含系统日历 / 其它 App 建的，只读日历不进来）。
     * 按 id 去重（managed 优先）、按 startMillis 升序。
     * 对账仍走 [queryManagedEvents]，不要用这个方法，免得系统日历事件污染对账口径。
     */
    fun queryHomeEvents(ledgerEventIds: Set<Long>, fromMillis: Long, toMillis: Long): List<TodoItem> {
        val managed = queryManagedEvents(ledgerEventIds)
        val visible = listAllEvents(fromMillis, toMillis).map { HomeEvents.fromEventInfo(it) }
        return HomeEvents.merge(managed, visible)
    }

    // ---------------- 全部日程（不只本 App 写的） ----------------

    data class EventInfo(
        val id: Long,
        val title: String,
        val startMillis: Long,
        val endMillis: Long,
        val calendarId: Long,
        val calendarName: String,
        /** 是不是 Bellnote 写过的事件 */
        val isOwn: Boolean,
        val allDay: Boolean,
        val note: String?,
        /** 从 RRULE 读出的重复规则，首页卡片显示用（默认不重复，不破旧构造）。 */
        val repeat: RepeatRule = RepeatRule.NONE
    )

    /**
     * 读出手机日历里这段时间的全部事件（含别的 App / 手动在日历里建的），
     * 供「全部日程」页浏览和管理。只覆盖可写日历（订阅类只读日历不进来）。
     */
    fun listAllEvents(fromMillis: Long, toMillis: Long): List<EventInfo> {
        val calendars = listCalendars().associateBy { it.id }
        if (calendars.isEmpty()) return emptyList()
        val projection = arrayOf(
            Events._ID, Events.TITLE, Events.DTSTART, Events.DTEND, Events.DURATION,
            Events.DESCRIPTION, Events.ORGANIZER, Events.CALENDAR_ID, Events.ALL_DAY,
            Events.RRULE
        )
        val items = mutableListOf<EventInfo>()
        try {
            val selection = "${Events.DTSTART} >= ? AND ${Events.DTSTART} <= ? AND ${Events.DELETED} = 0"
            context.contentResolver.query(
                Events.CONTENT_URI, projection, selection,
                arrayOf(fromMillis.toString(), toMillis.toString()),
                "${Events.DTSTART} ASC"
            )?.use { cursor ->
                val idIdx = cursor.getColumnIndex(Events._ID)
                val titleIdx = cursor.getColumnIndex(Events.TITLE)
                val startIdx = cursor.getColumnIndex(Events.DTSTART)
                val endIdx = cursor.getColumnIndex(Events.DTEND)
                val durationCol = cursor.getColumnIndex(Events.DURATION)
                val descIdx = cursor.getColumnIndex(Events.DESCRIPTION)
                val organizerIdx = cursor.getColumnIndex(Events.ORGANIZER)
                val calIdx = cursor.getColumnIndex(Events.CALENDAR_ID)
                val allDayIdx = cursor.getColumnIndex(Events.ALL_DAY)
                val rruleIdx = cursor.getColumnIndex(Events.RRULE)
                while (cursor.moveToNext()) {
                    if (idIdx < 0 || startIdx < 0) continue
                    val calendarId = if (calIdx >= 0) cursor.getLong(calIdx) else -1L
                    val calendar = calendars[calendarId] ?: continue
                    val start = cursor.getLong(startIdx)
                    val end = if (endIdx >= 0 && !cursor.isNull(endIdx)) cursor.getLong(endIdx) else start
                    val rruleRaw = if (rruleIdx >= 0) cursor.getString(rruleIdx) else null
                    val rawDur = if (durationCol >= 0 && !cursor.isNull(durationCol)) cursor.getString(durationCol) else null
                    // 重复事件的 DTEND 常为空、时长在 DURATION 里；纳入时不能把时长记成 1 分钟（3.22.4）
                    val duration = EventDuration.fromFields(start, end, rruleRaw, rawDur)
                    val description = if (descIdx >= 0) cursor.getString(descIdx) else null
                    val organizer = if (organizerIdx >= 0) cursor.getString(organizerIdx) else null
                    items.add(
                        EventInfo(
                            id = cursor.getLong(idIdx),
                            title = if (titleIdx >= 0) cursor.getString(titleIdx).orEmpty() else "",
                            startMillis = start,
                            endMillis = start + duration * 60_000L,
                            calendarId = calendarId,
                            calendarName = calendar.displayName,
                            isOwn = isOwnMarker(description, organizer),
                            allDay = allDayIdx >= 0 && cursor.getInt(allDayIdx) == 1,
                            note = stripDescription(description),
                            repeat = RepeatRule.fromRaw(rruleRaw)
                        )
                    )
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "读取全部日程失败", e)
        }
        return items
    }

    private fun isOwnMarker(description: String?, organizer: String?): Boolean {
        if (organizer == ORGANIZER || organizer == LEGACY_ORGANIZER) return true
        val d = description ?: return false
        return d.contains(MARKER) || d.contains(LEGACY_MARKER)
    }

    // ---------------- 跨设备同步：系统日历扫描与「同步日程」镜像 ----------------

    /** Attendees 三态（B5）：查不到/无权限/异常 = UNKNOWN（调用方必须按可能含参会人 → 只读）。 */
    enum class AttendeeState { NONE, PRESENT, UNKNOWN }

    /** 按 eventId 查一条事件的三态结果（B3）：Found / 成功且确无此事件(含已删) / 查询不可用（异常、无权限、cursor=null）。 */
    sealed class EventLookup {
        data class Found(val event: com.bellnote.sync.ExternalCalendarEvent) : EventLookup()
        object Absent : EventLookup()
        object Unavailable : EventLookup()
    }

    /**
     * 可写来源日历（含镜像日历「同步日程」——可编辑镜像的本地改动也要能被扫描并生成版本，B4）；
     * 只排除 Bellnote 自己的「待办」日历。查询失败/无读权限返回空集（调用方不得据此写墓碑）。
     */
    fun syncSourceCalendarIds(): Set<Long> {
        if (!Prefs.hasCalendarReadPermission(context)) return emptySet()
        return listCalendars().filter {
            it.accountName != ACCOUNT_NAME && it.accountName != LEGACY_ACCOUNT_NAME
        }.map { it.id }.toSet()
    }

    /** Attendees 三态查询（B5 fail-closed）：异常 / cursor=null / 表不存在都返回 UNKNOWN。 */
    fun attendeeState(eventId: Long): AttendeeState {
        if (eventId <= 0) return AttendeeState.UNKNOWN
        return try {
            val cursor = context.contentResolver.query(
                android.provider.CalendarContract.Attendees.CONTENT_URI,
                arrayOf(android.provider.CalendarContract.Attendees._ID),
                "${android.provider.CalendarContract.Attendees.EVENT_ID} = ?",
                arrayOf(eventId.toString()), null
            )
            if (cursor == null) {
                AttendeeState.UNKNOWN
            } else {
                cursor.use { if (it.moveToFirst()) AttendeeState.PRESENT else AttendeeState.NONE }
            }
        } catch (e: Exception) {
            Log.w(TAG, "查询参会人失败（按不确定→只读处理）", e)
            AttendeeState.UNKNOWN
        }
    }

    /**
     * 扫描候选（B7）：可写来源日历里 DELETED=0 且 可能还没结束的事件——
     * `DTSTART >= fromMillis` OR 有 RRULE OR `DTEND > fromMillis`（开始早于两天前但还没结束）
     * OR `DTEND IS NULL AND DURATION IS NOT NULL`（只有 DURATION 的长事件）。真正纳入与否由
     * 纯函数 CalendarScope.include 判。
     * B3：查询异常 / cursor=null / 无读权限 → 返回 null（调用方必须整轮不写墓碑、不删）。成功且没有 → emptyList。
     * Bellnote 账本自己写的事件（标记/组织者）在这里就排除，绝不重复纳入。
     */
    fun listScopeCandidateEventsOrNull(fromMillis: Long): List<com.bellnote.sync.ExternalCalendarEvent>? {
        if (!Prefs.hasCalendarReadPermission(context)) return null
        val allowed = syncSourceCalendarIds()
        if (allowed.isEmpty()) return emptyList()
        val projection = arrayOf(
            Events._ID, Events.TITLE, Events.DTSTART, Events.DTEND, Events.DURATION, Events.RRULE,
            Events.DESCRIPTION, Events.EVENT_LOCATION, Events.CALENDAR_ID, Events.ALL_DAY,
            Events.ORGANIZER
        )
        val out = ArrayList<com.bellnote.sync.ExternalCalendarEvent>()
        try {
            val selection = "${Events.DELETED} = 0 AND (" +
                "${Events.DTSTART} >= ? OR ${Events.RRULE} IS NOT NULL OR ${Events.DTEND} > ? OR " +
                "(${Events.DTEND} IS NULL AND ${Events.DURATION} IS NOT NULL))"
            val cursor = context.contentResolver.query(
                Events.CONTENT_URI, projection, selection,
                arrayOf(fromMillis.toString(), fromMillis.toString()), "${Events.DTSTART} ASC"
            ) ?: return null
            cursor.use { c ->
                val idxId = c.getColumnIndexOrThrow(Events._ID)
                val idxTitle = c.getColumnIndex(Events.TITLE)
                val idxStart = c.getColumnIndexOrThrow(Events.DTSTART)
                val idxEnd = c.getColumnIndex(Events.DTEND)
                val idxDur = c.getColumnIndex(Events.DURATION)
                val idxRule = c.getColumnIndex(Events.RRULE)
                val idxDesc = c.getColumnIndex(Events.DESCRIPTION)
                val idxLoc = c.getColumnIndex(Events.EVENT_LOCATION)
                val idxCal = c.getColumnIndex(Events.CALENDAR_ID)
                val idxAllDay = c.getColumnIndex(Events.ALL_DAY)
                val idxOrg = c.getColumnIndex(Events.ORGANIZER)
                while (c.moveToNext()) {
                    val calId = if (idxCal >= 0) c.getLong(idxCal) else -1L
                    if (calId !in allowed) continue
                    val desc = if (idxDesc >= 0) c.getString(idxDesc) else null
                    val org = if (idxOrg >= 0) c.getString(idxOrg) else null
                    if (isOwnMarker(desc, org)) continue
                    val id = c.getLong(idxId)
                    val end = if (idxEnd >= 0 && !c.isNull(idxEnd)) c.getLong(idxEnd) else null
                    val att = attendeeState(id)
                    out.add(
                        com.bellnote.sync.ExternalCalendarEvent(
                            eventId = id,
                            calendarId = calId,
                            title = if (idxTitle >= 0) c.getString(idxTitle).orEmpty() else "",
                            startMillis = c.getLong(idxStart),
                            endMillis = end,
                            allDay = idxAllDay >= 0 && c.getInt(idxAllDay) == 1,
                            location = if (idxLoc >= 0) c.getString(idxLoc) else null,
                            description = desc,
                            rrule = if (idxRule >= 0) c.getString(idxRule) else null,
                            durationRaw = if (idxDur >= 0) c.getString(idxDur) else null,
                            hasAttendees = att == AttendeeState.PRESENT,
                            attendeesUnknown = att == AttendeeState.UNKNOWN
                        )
                    )
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "扫描系统日历失败", e)
            return null
        }
        return out
    }

    /** 旧签名，保留给不关心三态的老调用（范围引擎已改用 OrNull 版本）。 */
    fun listScopeCandidateEvents(fromMillis: Long): List<com.bellnote.sync.ExternalCalendarEvent> =
        listScopeCandidateEventsOrNull(fromMillis) ?: emptyList()

    /**
     * 按 eventId 读一条系统日历事件的三态结果（B3）：Found / 成功且确无此事件（含 DELETED != 0）/ Unavailable
     * （无读权限、查询异常、cursor=null）。只有 Absent 才能当 missing。
     */
    fun lookupExternalEvent(eventId: Long): EventLookup {
        if (eventId <= 0) return EventLookup.Absent
        if (!Prefs.hasCalendarReadPermission(context)) return EventLookup.Unavailable
        val projection = arrayOf(
            Events._ID, Events.TITLE, Events.DTSTART, Events.DTEND, Events.DURATION, Events.RRULE,
            Events.DESCRIPTION, Events.EVENT_LOCATION, Events.CALENDAR_ID, Events.ALL_DAY,
            Events.ORGANIZER, Events.DELETED
        )
        return try {
            val cursor = context.contentResolver.query(
                ContentUris.withAppendedId(Events.CONTENT_URI, eventId), projection, null, null, null
            ) ?: return EventLookup.Unavailable
            cursor.use { c ->
                if (!c.moveToFirst()) return EventLookup.Absent
                val del = c.getColumnIndex(Events.DELETED)
                if (del >= 0 && c.getInt(del) != 0) return EventLookup.Absent
                val id = c.getLong(c.getColumnIndexOrThrow(Events._ID))
                val descIdx = c.getColumnIndex(Events.DESCRIPTION)
                val endIdx = c.getColumnIndex(Events.DTEND)
                val durIdx = c.getColumnIndex(Events.DURATION)
                val ruleIdx = c.getColumnIndex(Events.RRULE)
                val locIdx = c.getColumnIndex(Events.EVENT_LOCATION)
                val calIdx = c.getColumnIndex(Events.CALENDAR_ID)
                val allDayIdx = c.getColumnIndex(Events.ALL_DAY)
                val att = attendeeState(id)
                EventLookup.Found(
                    com.bellnote.sync.ExternalCalendarEvent(
                        eventId = id,
                        calendarId = if (calIdx >= 0) c.getLong(calIdx) else -1L,
                        title = c.getString(c.getColumnIndex(Events.TITLE)).orEmpty(),
                        startMillis = c.getLong(c.getColumnIndex(Events.DTSTART)),
                        endMillis = if (endIdx >= 0 && !c.isNull(endIdx)) c.getLong(endIdx) else null,
                        allDay = allDayIdx >= 0 && c.getInt(allDayIdx) == 1,
                        location = if (locIdx >= 0) c.getString(locIdx) else null,
                        description = if (descIdx >= 0) c.getString(descIdx) else null,
                        rrule = if (ruleIdx >= 0) c.getString(ruleIdx) else null,
                        durationRaw = if (durIdx >= 0) c.getString(durIdx) else null,
                        hasAttendees = att == AttendeeState.PRESENT,
                        attendeesUnknown = att == AttendeeState.UNKNOWN
                    )
                )
            }
        } catch (e: Exception) {
            Log.w(TAG, "读取系统日历事件失败（按不可用处理，不当 missing）", e)
            EventLookup.Unavailable
        }
    }

    /** 旧便捷签名（null 无法区分「确实不存在」与「查询失败」；同步引擎已改用 lookupExternalEvent）。 */
    fun loadExternalEvent(eventId: Long): com.bellnote.sync.ExternalCalendarEvent? =
        (lookupExternalEvent(eventId) as? EventLookup.Found)?.event

    /** 镜像日历「同步日程」的 id；还没建过返回 -1。 */
    fun syncCalendarId(): Long = listCalendars().firstOrNull { it.accountName == SYNC_ACCOUNT_NAME }?.id ?: -1L

    /**
     * 确保本机有一本独立的本机日历「同步日程」（账户 bellnote-sync@local，和 Bellnote 的「待办」、
     * 用户的 Google/邮箱账号都分开）。返回日历 id；失败 -1。
     */
    fun ensureSyncCalendarId(): Long {
        syncCalendarId().let { if (it > 0) return it }
        if (!Prefs.hasCalendarPermission(context)) return -1L
        val insertUri = Calendars.CONTENT_URI.buildUpon()
            .appendQueryParameter(CalendarContract.CALLER_IS_SYNCADAPTER, "true")
            .appendQueryParameter(Calendars.ACCOUNT_NAME, SYNC_ACCOUNT_NAME)
            .appendQueryParameter(Calendars.ACCOUNT_TYPE, CalendarContract.ACCOUNT_TYPE_LOCAL)
            .build()
        val values = ContentValues().apply {
            put(Calendars.ACCOUNT_NAME, SYNC_ACCOUNT_NAME)
            put(Calendars.ACCOUNT_TYPE, CalendarContract.ACCOUNT_TYPE_LOCAL)
            put(Calendars.NAME, SYNC_CALENDAR_NAME)
            put(Calendars.CALENDAR_DISPLAY_NAME, SYNC_CALENDAR_NAME)
            put(Calendars.CALENDAR_COLOR, 0xFF3A5A78.toInt())
            put(Calendars.CALENDAR_ACCESS_LEVEL, Calendars.CAL_ACCESS_OWNER)
            put(Calendars.OWNER_ACCOUNT, SYNC_ACCOUNT_NAME)
            put(Calendars.VISIBLE, 1)
            put(Calendars.SYNC_EVENTS, 1)
            put(Calendars.CALENDAR_TIME_ZONE, TimeZone.getDefault().id)
        }
        val created = try {
            context.contentResolver.insert(insertUri, values)?.let { ContentUris.parseId(it) } ?: -1L
        } catch (e: Exception) {
            Log.w(TAG, "创建「$SYNC_CALENDAR_NAME」日历失败", e)
            -1L
        }
        if (created > 0) return created
        return syncCalendarId()
    }

    /**
     * 把一条系统日程镜像写进「同步日程」。只写普通事件字段：标题/时间/全天/地点/备注/原始 RRULE+DURATION；
     * **绝不写 ATTENDEES / GUESTS / ORGANIZER**，不创建邀请；提醒用本机默认设置。
     */
    private fun syncEventValues(content: com.bellnote.sync.TodoContent, calendarId: Long): ContentValues {
        val values = ContentValues()
        if (calendarId > 0) values.put(Events.CALENDAR_ID, calendarId)
        values.put(Events.TITLE, content.title)
        if (content.note != null) values.put(Events.DESCRIPTION, content.note) else values.putNull(Events.DESCRIPTION)
        if (content.location != null) values.put(Events.EVENT_LOCATION, content.location) else values.putNull(Events.EVENT_LOCATION)
        values.put(Events.DTSTART, AllDayDates.eventStart(content.startMillis, content.allDay))
        values.put(Events.ALL_DAY, if (content.allDay) 1 else 0)
        values.put(Events.EVENT_TIMEZONE, AllDayDates.timeZoneId(content.allDay, TimeZone.getDefault().id))
        values.put(Events.HAS_ALARM, 1)
        values.put(Events.STATUS, Events.STATUS_CONFIRMED)
        val rule = content.rrule
        if (!rule.isNullOrBlank()) {
            values.put(Events.RRULE, rule)
            values.put(Events.DURATION, content.durationRaw ?: rfcDuration(content.durationMinutes))
            values.putNull(Events.DTEND)
        } else {
            values.putNull(Events.RRULE)
            values.putNull(Events.DURATION)
            values.put(Events.DTEND, AllDayDates.eventEnd(content.startMillis, content.durationMinutes, content.allDay))
        }
        return values
    }

    fun insertSyncEvent(content: com.bellnote.sync.TodoContent, calendarId: Long): Long {
        val id = try {
            context.contentResolver.insert(Events.CONTENT_URI, syncEventValues(content, calendarId))
                ?.let { ContentUris.parseId(it) } ?: -1L
        } catch (e: Exception) {
            Log.w(TAG, "写「$SYNC_CALENDAR_NAME」事件失败", e)
            -1L
        }
        if (id > 0) addReminders(id, Prefs.remindMinutes(context))
        return id
    }

    fun updateSyncEvent(eventId: Long, content: com.bellnote.sync.TodoContent, calendarId: Long): Boolean {
        val ok = try {
            context.contentResolver.update(
                ContentUris.withAppendedId(Events.CONTENT_URI, eventId), syncEventValues(content, calendarId), null, null
            ) > 0
        } catch (e: Exception) {
            Log.w(TAG, "更新「$SYNC_CALENDAR_NAME」事件失败", e)
            false
        }
        if (ok) {
            clearReminders(eventId)
            addReminders(eventId, Prefs.remindMinutes(context))
        }
        return ok
    }

    /**
     * 把远端合并结果写回「本机原件」（只用于归属设备自己的原日历事件，且只用于无参会人的可双向记录）。
     * 只改用户可见字段；不改 CALENDAR_ID、不写 ORGANIZER/ATTENDEES、不动原有提醒。
     */
    fun updateExternalEvent(eventId: Long, content: com.bellnote.sync.TodoContent): Boolean {
        val values = ContentValues().apply {
            put(Events.TITLE, content.title)
            if (content.note != null) put(Events.DESCRIPTION, content.note) else putNull(Events.DESCRIPTION)
            if (content.location != null) put(Events.EVENT_LOCATION, content.location) else putNull(Events.EVENT_LOCATION)
            put(Events.DTSTART, AllDayDates.eventStart(content.startMillis, content.allDay))
            put(Events.ALL_DAY, if (content.allDay) 1 else 0)
            put(Events.EVENT_TIMEZONE, AllDayDates.timeZoneId(content.allDay, TimeZone.getDefault().id))
            val rule = content.rrule
            if (!rule.isNullOrBlank()) {
                put(Events.RRULE, rule)
                put(Events.DURATION, content.durationRaw ?: rfcDuration(content.durationMinutes))
                putNull(Events.DTEND)
            } else {
                putNull(Events.RRULE)
                putNull(Events.DURATION)
                put(Events.DTEND, AllDayDates.eventEnd(content.startMillis, content.durationMinutes, content.allDay))
            }
        }
        return try {
            context.contentResolver.update(
                ContentUris.withAppendedId(Events.CONTENT_URI, eventId), values, null, null
            ) > 0
        } catch (e: Exception) {
            Log.w(TAG, "更新本机原件失败", e)
            false
        }
    }

    /** 崩溃窗口恢复：镜像插入成功但没来得及记映射时，按「日历 + 标题 + 开始 + 全天」exact 认回。 */
    fun findSyncEvent(calendarId: Long, title: String, startMillis: Long, allDay: Boolean): Long? {
        if (calendarId <= 0) return null
        return try {
            context.contentResolver.query(
                Events.CONTENT_URI,
                arrayOf(Events._ID, Events.TITLE, Events.DTSTART, Events.ALL_DAY),
                "${Events.CALENDAR_ID} = ? AND ${Events.DELETED} = 0 AND ${Events.DTSTART} = ?",
                arrayOf(calendarId.toString(), startMillis.toString()), null
            )?.use { c ->
                while (c.moveToNext()) {
                    val t = c.getString(c.getColumnIndex(Events.TITLE)).orEmpty()
                    val ad = c.getInt(c.getColumnIndex(Events.ALL_DAY)) == 1
                    if (t == title && ad == allDay) return c.getLong(c.getColumnIndex(Events._ID))
                }
                null
            }
        } catch (e: Exception) {
            null
        }
    }

    // ---------------- 内部实现 ----------------

    private fun collect(cursor: android.database.Cursor, items: MutableList<TodoItem>) {
        val idIdx = cursor.getColumnIndex(Events._ID)
        val titleIdx = cursor.getColumnIndex(Events.TITLE)
        val startIdx = cursor.getColumnIndex(Events.DTSTART)
        val endIdx = cursor.getColumnIndex(Events.DTEND)
        val durationIdx = cursor.getColumnIndex(Events.DURATION)
        val rruleIdx = cursor.getColumnIndex(Events.RRULE)
        val descIdx = cursor.getColumnIndex(Events.DESCRIPTION)
        val calIdx = cursor.getColumnIndex(Events.CALENDAR_ID)
        val allDayIdx = cursor.getColumnIndex(Events.ALL_DAY)
        while (cursor.moveToNext()) {
            if (idIdx < 0 || startIdx < 0) continue
            val start = cursor.getLong(startIdx)
            val end = if (endIdx >= 0 && !cursor.isNull(endIdx)) cursor.getLong(endIdx) else 0L
            val rrule = if (rruleIdx >= 0) cursor.getString(rruleIdx) else null
                val rawDur = if (durationIdx >= 0 && !cursor.isNull(durationIdx)) cursor.getString(durationIdx) else null
            val duration = EventDuration.fromFields(start, end, rrule, rawDur)
            val itemAllDay = allDayIdx >= 0 && !cursor.isNull(allDayIdx) && cursor.getInt(allDayIdx) == 1
            items.add(
                TodoItem(
                    id = cursor.getLong(idIdx),
                    title = if (titleIdx >= 0) cursor.getString(titleIdx).orEmpty() else "",
                    startMillis = if (itemAllDay) AllDayDates.utcStart(start) else start,
                    durationMinutes = duration,
                    note = stripDescription(if (descIdx >= 0) cursor.getString(descIdx) else null),
                    repeat = RepeatRule.fromRaw(rrule),
                    calendarId = if (calIdx >= 0) cursor.getLong(calIdx) else -1L,
                    allDay = itemAllDay
                )
            )
        }
    }

    private fun insertWithFallback(spec: TodoSpec, calendarId: Long): Long {
        if (calendarId <= 0) return -1L
        // 1) 完整字段（含 ORGANIZER 标记）
        val full = eventValues(spec, calendarId).apply { put(Events.ORGANIZER, ORGANIZER) }
        try {
            context.contentResolver.insert(Events.CONTENT_URI, full)?.let { return ContentUris.parseId(it) }
        } catch (e: Exception) {
            Log.w(TAG, "插入（含 ORGANIZER）失败，降级重试", e)
        }
        // 2) 不含 ORGANIZER
        try {
            context.contentResolver.insert(Events.CONTENT_URI, eventValues(spec, calendarId))?.let {
                return ContentUris.parseId(it)
            }
        } catch (e: Exception) {
            Log.w(TAG, "插入（不含 ORGANIZER）失败，用最小字段重试", e)
        }
        // 3) 最小字段
        val times = CalendarWriteRules.minimalTimes(spec, TimeZone.getDefault().id)
        val minimal = ContentValues().apply {
            put(Events.CALENDAR_ID, calendarId)
            put(Events.TITLE, spec.title)
            put(Events.DESCRIPTION, buildDescription(spec.note))
            put(Events.DTSTART, times.dtstart)
            put(Events.DTEND, times.dtend)
            put(Events.ALL_DAY, if (spec.allDay) 1 else 0)
            put(Events.EVENT_TIMEZONE, times.timezone)
        }
        return try {
            context.contentResolver.insert(Events.CONTENT_URI, minimal)?.let { ContentUris.parseId(it) } ?: -1L
        } catch (e: Exception) {
            Log.w(TAG, "插入失败", e)
            -1L
        }
    }

    /**
     * 更新已有事件要写的字段：重复事件用 [rruleToWrite]（频率未变时为原 RRULE 原文），
     * DURATION 仍按本次 spec 写；改为不重复时照旧清空 RRULE/DURATION。
     */
    private fun eventValuesForUpdate(spec: TodoSpec, calendarId: Long, rruleToWrite: String?): ContentValues =
        eventValues(spec, calendarId).apply {
            if (spec.repeat == RepeatRule.NONE) {
                putNull(Events.RRULE)
                putNull(Events.DURATION)
            } else {
                putNull(Events.DTEND)
                if (rruleToWrite != null) put(Events.RRULE, rruleToWrite)
            }
        }

    private fun eventValues(spec: TodoSpec, calendarId: Long): ContentValues = ContentValues().apply {
        // 只写模式下拿不到（也不想猜）日历 id：不写 CALENDAR_ID，别把事件挪到 id=-1 的日历里
        if (calendarId > 0) put(Events.CALENDAR_ID, calendarId)
        put(Events.TITLE, spec.title)
        put(Events.DESCRIPTION, buildDescription(spec.note))
        put(Events.DTSTART, AllDayDates.eventStart(spec.startMillis, spec.allDay))
        put(Events.ALL_DAY, if (spec.allDay) 1 else 0)
        put(Events.EVENT_TIMEZONE, AllDayDates.timeZoneId(spec.allDay, TimeZone.getDefault().id))
        put(Events.HAS_ALARM, 1)
        put(Events.STATUS, Events.STATUS_CONFIRMED)
        if (spec.repeat == RepeatRule.NONE) {
            put(Events.DTEND, AllDayDates.eventEnd(spec.startMillis, spec.durationMinutes, spec.allDay))
        } else {
            put(Events.DURATION, rfcDuration(if (spec.allDay) AllDayDates.wholeDayMinutes(spec.durationMinutes) else spec.durationMinutes))
            put(Events.RRULE, spec.repeat.rrule)
        }
    }

    private fun addReminders(eventId: Long, minutes: List<Int>) {
        for (minute in minutes) {
            val values = ContentValues().apply {
                put(Reminders.EVENT_ID, eventId)
                put(Reminders.MINUTES, minute)
                put(Reminders.METHOD, Reminders.METHOD_ALERT)
            }
            try {
                context.contentResolver.insert(Reminders.CONTENT_URI, values)
            } catch (e: Exception) {
                Log.w(TAG, "写提醒失败：$minute 分钟", e)
            }
        }
    }

    private fun clearReminders(eventId: Long) {
        try {
            context.contentResolver.delete(
                Reminders.CONTENT_URI, "${Reminders.EVENT_ID} = ?", arrayOf(eventId.toString())
            )
        } catch (e: Exception) {
            Log.w(TAG, "清旧提醒失败", e)
        }
    }

    private fun buildDescription(note: String?): String {
        val text = StringBuilder()
        if (!note.isNullOrBlank()) text.append(note.trim()).append("\n\n")
        text.append("— 由 Bellnote 创建 $MARKER")
        return text.toString()
    }

    private fun stripDescription(description: String?): String? {
        if (description.isNullOrBlank()) return null
        val cleaned = description
            .replace("— 由 Bellnote 创建 $MARKER", "")
            .replace("— 由 ntfy 待办日历创建 $LEGACY_MARKER", "")
            .replace(MARKER, "")
            .replace(LEGACY_MARKER, "")
            .trim()
        return cleaned.ifBlank { null }
    }

    private fun rfcDuration(minutes: Int): String {
        val safe = if (minutes <= 0) 60 else minutes
        val hours = safe / 60
        val mins = safe % 60
        val sb = StringBuilder("PT")
        if (hours > 0) sb.append(hours).append("H")
        if (mins > 0 || hours == 0) sb.append(mins).append("M")
        return sb.toString()
    }

    /** 解析 "PT90M" / "PT1H30M" / "P1D" 这类时长。 */
    private fun durationMinutes(rfc: String?): Int {
        if (rfc.isNullOrBlank()) return DEFAULT_DURATION_MINUTES
        val days = Regex("(\\d+)D").find(rfc)?.groupValues?.get(1)?.toIntOrNull() ?: 0
        val hours = Regex("(\\d+)H").find(rfc)?.groupValues?.get(1)?.toIntOrNull() ?: 0
        val mins = Regex("(\\d+)M").find(rfc)?.groupValues?.get(1)?.toIntOrNull() ?: 0
        val total = days * 24 * 60 + hours * 60 + mins
        return if (total <= 0) DEFAULT_DURATION_MINUTES else total
    }

    companion object {
        private const val TAG = "CalendarRepository"
        const val MARKER = "[bellnote]"
        const val ORGANIZER = "bellnote@local"
        const val ACCOUNT_NAME = "bellnote@local"

        /** 旧版本（改名 ntfy 待办日历 时期）写下的标记，查询时要一起认，否则老事件会消失。 */
        const val LEGACY_MARKER = "[ntfy-calendar-app]"
        const val LEGACY_ORGANIZER = "ntfy-calendar-app@local"
        const val LEGACY_ACCOUNT_NAME = "ntfy-calendar-app@local"

        /** 跨设备同步收到的系统日程只落在这本独立的本机日历（local account，不混进「待办」或用户账号）。 */
        const val SYNC_CALENDAR_NAME = "同步日程"
        const val SYNC_ACCOUNT_NAME = "bellnote-sync@local"

        const val NTFY_PACKAGE = "io.heckel.ntfy"

        /**
         * 纯逻辑：把 own 列表与账本 eventId 补读回来的事件并起来。
         * 按 id 去重（own 优先）、按 startMillis 升序；非正 id 不读，
         * 单条读完为空或抛异常只跳过它，不影响其它条目。
         */
        fun mergeManaged(
            own: List<TodoItem>,
            ledgerEventIds: Set<Long>,
            load: (Long) -> TodoItem?
        ): List<TodoItem> {
            val byId = LinkedHashMap<Long, TodoItem>()
            for (item in own) byId.putIfAbsent(item.id, item)
            for (id in ledgerEventIds) {
                if (id <= 0 || byId.containsKey(id)) continue
                val item = try {
                    load(id)
                } catch (e: Exception) {
                    null
                }
                if (item != null) byId[item.id] = item
            }
            return byId.values.sortedBy { it.startMillis }
        }
    }
}
