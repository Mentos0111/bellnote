package com.bellnote.sync

import java.time.DayOfWeek
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.LocalTime
import java.time.YearMonth
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.temporal.ChronoUnit
import java.time.temporal.TemporalAdjusters
import com.bellnote.data.AllDayDates

/**
 * 系统日历扫描的纯 JVM 口径（不依赖 android.*，可直接在电脑上跑单测）。
 *
 * 纳入范围：可写日历（调用方只传可写日历、排除 Bellnote 的「待办」与镜像「同步日程」）、
 * **今天本地零点起仍未结束**的日程：
 *  - 非重复普通/跨天事件：结束时间 > 今天本地零点；没有结束、也没有 DURATION 的事件按开始时刻当作
 *    零长度：开始 >= 今天零点才算（昨天以前又没有结束的旧事件不搬）。
 *  - 全天事件：Android 把全天日期存成 UTC 零点（结束是「不含」的那天）。按「本地日期」换算，
 *    结束那天本地零点 > 今天零点才纳入 → 昨天结束的不纳入，今天/跨天/未来的纳入。
 *  - 重复事件：整条系列一个记录（不展开实例），保留原始 RRULE。无 COUNT 无 UNTIL = 无限重复 → 纳入；
 *    有 COUNT/UNTIL 的按规则算出最后一次发生是否还没结束；真解析不了的字段/规则 → 保守纳入（宁可多带，
 *    不能漏掉未来日程）；多年以前就结束的有限重复（COUNT/UNTIL 已过）不纳入。
 */
data class ExternalCalendarEvent(
    val eventId: Long,
    val calendarId: Long,
    val title: String,
    val startMillis: Long,
    /** null/0 = 没有 DTEND（重复事件按规范只有 DURATION）。 */
    val endMillis: Long?,
    val allDay: Boolean,
    val location: String?,
    val description: String?,
    /** 原始 RRULE（无 "RRULE:" 前缀；可能多行，取第一条）。 */
    val rrule: String?,
    /** 原始 DURATION（RFC5545）。 */
    val durationRaw: String?,
    /** 有参会人（Attendees 非空）→ 只读单向。 */
    val hasAttendees: Boolean,
    /** Attendees 表查不到 / 无权限 / 异常 → 不确定；按 fail-closed 当只读（B5）。 */
    val attendeesUnknown: Boolean = false
) {
    /** 只要「有参会人」或「不确定是否没有参会人」，就不许把远端结果写回这个原件。 */
    val maybeAttendees: Boolean get() = hasAttendees || attendeesUnknown
}

object CalendarScope {
    const val DEFAULT_DURATION_MINUTES = 60
    private const val DAY_MILLIS = 86_400_000L
    private const val MAX_RECURRENCE_PERIODS = 8_000

    /** 这条系统事件是否属于「今天起仍未结束」。 */
    fun include(event: ExternalCalendarEvent, todayStartMillis: Long, zone: ZoneId = ZoneId.systemDefault()): Boolean {
        val todayDate = Instant.ofEpochMilli(todayStartMillis).atZone(zone).toLocalDate()
        val rrule = event.rrule?.trim()?.takeIf { it.isNotEmpty() }
        if (rrule != null) {
            val startLocal = recurrenceStartLocal(event, zone)
            val duration = recurringDurationMillis(event)
            return recurrenceStillRelevant(rrule, startLocal, duration, todayStartMillis, zone, todayDate)
        }
        val end: Long = when {
            event.allDay -> allDayLocalEnd(event, zone)
            else -> {
                val e = event.endMillis ?: 0L
                if (e > event.startMillis) e else event.startMillis + (parseRfcDurationMillis(event.durationRaw) ?: 0L)
            }
        }
        return if (end > event.startMillis) end > todayStartMillis else event.startMillis >= todayStartMillis
    }

    /** 全天事件的本地日期（Android 全天存 UTC 零点；个别厂商存本地零点，两者都认）。 */
    fun allDayLocalDate(utcMillis: Long, zone: ZoneId): LocalDate {
        val utc = Instant.ofEpochMilli(utcMillis).atZone(ZoneOffset.UTC)
        return if (utc.toLocalTime() == LocalTime.MIDNIGHT) utc.toLocalDate()
        else Instant.ofEpochMilli(utcMillis).atZone(zone).toLocalDate()
    }

    private fun allDayLocalEnd(event: ExternalCalendarEvent, zone: ZoneId): Long {
        val startDate = allDayLocalDate(event.startMillis, zone)
        val endMillis = event.endMillis ?: 0L
        if (endMillis > event.startMillis) {
            val endDate = allDayLocalDate(endMillis, zone)
            if (endDate.isAfter(startDate)) return endDate.atStartOfDay(zone).toInstant().toEpochMilli()
        }
        val days = parseRfcDurationMillis(event.durationRaw)?.let { maxOf(1L, it / DAY_MILLIS) } ?: 1L
        return startDate.plusDays(days).atStartOfDay(zone).toInstant().toEpochMilli()
    }

    private fun recurrenceStartLocal(event: ExternalCalendarEvent, zone: ZoneId): LocalDateTime {
        return if (event.allDay) allDayLocalDate(event.startMillis, zone).atStartOfDay()
        else Instant.ofEpochMilli(event.startMillis).atZone(zone).toLocalDateTime()
    }

    private fun recurringDurationMillis(event: ExternalCalendarEvent): Long {
        parseRfcDurationMillis(event.durationRaw)?.let { if (it > 0) return it }
        val e = event.endMillis ?: 0L
        if (!event.allDay && e > event.startMillis) return e - event.startMillis
        return if (event.allDay) DAY_MILLIS else 60 * 60_000L
    }

    /** 解析 RFC5545 DURATION："P1D" / "PT1H30M" / "P1W" / "P1DT2H"。失败返回 null。 */
    fun parseRfcDurationMillis(raw: String?): Long? {
        val text = raw?.trim()?.uppercase() ?: return null
        if (text.isEmpty() || text[0] != 'P') return null
        val m = Regex("^P(?:(\\d+)W|(?:(\\d+)D)?(?:T(?:(\\d+)H)?(?:(\\d+)M)?(?:(\\d+)S)?)?)$").matchEntire(text) ?: return null
        val weeks = m.groupValues[1].toLongOrNull() ?: 0L
        val days = m.groupValues[2].toLongOrNull() ?: 0L
        val hours = m.groupValues[3].toLongOrNull() ?: 0L
        val minutes = m.groupValues[4].toLongOrNull() ?: 0L
        val seconds = m.groupValues[5].toLongOrNull() ?: 0L
        val ms = ((((weeks * 7 + days) * 24 + hours) * 60 + minutes) * 60 + seconds) * 1000L
        return if (ms > 0) ms else null
    }

    private data class Rule(
        val freq: String,
        val interval: Int,
        val byDay: List<Pair<Int?, DayOfWeek>>,
        val byMonthDay: List<Int>,
        val byMonth: List<Int>,
        val bySetPos: List<Int>,
        val wkst: DayOfWeek,
        val count: Int?,
        val until: LocalDateTime?,
        val untilDateOnly: LocalDate?
    )

    private fun parseRule(rrule: String): Rule? {
        val line = rrule.lineSequence().map { it.trim() }.firstOrNull { it.isNotEmpty() } ?: return null
        val body = line.removePrefix("RRULE:")
        val parts = HashMap<String, String>()
        for (p in body.split(';')) {
            val i = p.indexOf('=')
            if (i <= 0) continue
            parts[p.substring(0, i).trim().uppercase()] = p.substring(i + 1).trim()
        }
        val freq = parts["FREQ"]?.uppercase() ?: return null
        if (freq !in setOf("DAILY", "WEEKLY", "MONTHLY", "YEARLY")) return null
        val interval = parts["INTERVAL"]?.let { it.toIntOrNull() ?: return null }?.coerceAtLeast(1) ?: 1
        if (interval > 1000) return null
        val byDay = ArrayList<Pair<Int?, DayOfWeek>>()
        parts["BYDAY"]?.let { raw ->
            for (token in raw.split(',')) {
                val m = Regex("^([+-]?\\d+)?(MO|TU|WE|TH|FR|SA|SU)$", RegexOption.IGNORE_CASE).matchEntire(token.trim())
                    ?: return null
                val ord = m.groupValues[1].toIntOrNull()
                byDay.add(ord to dayOfWeek(m.groupValues[2]))
            }
        }
        val byMonthDay = parseIntList(parts["BYMONTHDAY"], -31..31) ?: return null
        if (byMonthDay.any { it == 0 }) return null
        val byMonth = parseIntList(parts["BYMONTH"], 1..12) ?: return null
        val bySetPos = parseIntList(parts["BYSETPOS"], -366..366) ?: return null
        if (bySetPos.any { it == 0 }) return null
        val wkst = parts["WKST"]?.let { dayOfWeek(it) } ?: DayOfWeek.MONDAY
        val count = parts["COUNT"]?.let { it.toIntOrNull() ?: return null }
        if (count != null && count <= 0) return null
        var untilLocal: LocalDateTime? = null
        var untilDate: LocalDate? = null
        parts["UNTIL"]?.let { raw ->
            val u = raw.uppercase().trim()
            if (Regex("^\\d{8}$").matches(u)) {
                val d = LocalDate.of(u.substring(0, 4).toInt(), u.substring(4, 6).toInt(), u.substring(6, 8).toInt())
                untilDate = d
                untilLocal = d.atTime(23, 59, 59)
            } else if (Regex("^\\d{8}T\\d{6}Z$").matches(u)) {
                val i = Instant.parse(
                    u.substring(0, 4) + "-" + u.substring(4, 6) + "-" + u.substring(6, 8) + "T" +
                        u.substring(9, 11) + ":" + u.substring(11, 13) + ":" + u.substring(13, 15) + "Z"
                )
                untilLocal = i.atZone(ZoneOffset.UTC).toLocalDateTime()
                untilDate = i.atZone(ZoneOffset.UTC).toLocalDate()
            } else if (Regex("^\\d{8}T\\d{6}$").matches(u)) {
                val local = LocalDateTime.of(
                    u.substring(0, 4).toInt(), u.substring(4, 6).toInt(), u.substring(6, 8).toInt(),
                    u.substring(9, 11).toInt(), u.substring(11, 13).toInt(), u.substring(13, 15).toInt()
                )
                untilLocal = local
                untilDate = local.toLocalDate()
            } else {
                return null
            }
        }
        return Rule(freq, interval, byDay, byMonthDay, byMonth, bySetPos, wkst, count, untilLocal, untilDate)
    }

    private fun parseIntList(raw: String?, range: IntRange): List<Int>? {
        if (raw == null) return emptyList()
        val out = ArrayList<Int>()
        for (t in raw.split(',')) {
            val v = t.trim().toIntOrNull() ?: return null
            if (v < range.first || v > range.last) return null
            out.add(v)
        }
        return out
    }

    private fun dayOfWeek(s: String): DayOfWeek = when (s.trim().uppercase()) {
        "MO" -> DayOfWeek.MONDAY
        "TU" -> DayOfWeek.TUESDAY
        "WE" -> DayOfWeek.WEDNESDAY
        "TH" -> DayOfWeek.THURSDAY
        "FR" -> DayOfWeek.FRIDAY
        "SA" -> DayOfWeek.SATURDAY
        else -> DayOfWeek.SUNDAY
    }

    /**
     * 有 COUNT/UNTIL 的重复系列：算出最后一次发生是否还没结束。
     * 解析不了 / 周期数超过上限 → 返回 true（保守纳入，不漏）。
     */
    fun recurrenceStillRelevant(
        rrule: String,
        startLocal: LocalDateTime,
        durationMillis: Long,
        todayStartMillis: Long,
        zone: ZoneId = ZoneId.systemDefault(),
        todayDate: LocalDate = Instant.ofEpochMilli(todayStartMillis).atZone(zone).toLocalDate()
    ): Boolean {
        val rule = parseRule(rrule) ?: return true
        if (rule.count == null && rule.until == null) return true

        // 快速路径：无 BY 过滤的简单日/周/月/年重复，直接用 COUNT 算最后一次。
        val noByFilter = rule.byDay.isEmpty() && rule.byMonthDay.isEmpty() && rule.byMonth.isEmpty() && rule.bySetPos.isEmpty()
        if (rule.count != null && noByFilter) {
            val n = rule.count.toLong() - 1
            val last: LocalDateTime = when (rule.freq) {
                "DAILY" -> startLocal.plusDays(n * rule.interval)
                "WEEKLY" -> startLocal.plusWeeks(n * rule.interval)
                "MONTHLY" -> startLocal.plusMonths(n * rule.interval)
                else -> startLocal.plusYears(n * rule.interval)
            }
            val lastEnd = last.atZone(zone).toInstant().toEpochMilli() + durationMillis
            return lastEnd > todayStartMillis
        }

        val untilLocal = rule.until
        var produced = 0
        var lastEnd = Long.MIN_VALUE
        for (period in 0 until MAX_RECURRENCE_PERIODS) {
            val dates = candidates(rule, startLocal.toLocalDate(), period) ?: return true
            if (dates.isEmpty()) continue
            for (date in dates) {
                if (date.isBefore(startLocal.toLocalDate())) continue
                val occ = date.atTime(startLocal.toLocalTime())
                if (untilLocal != null && occ.isAfter(untilLocal)) return lastEnd > todayStartMillis
                produced++
                val epoch = occ.atZone(zone).toInstant().toEpochMilli()
                lastEnd = epoch + durationMillis
                if (lastEnd > todayStartMillis) return true
                if (rule.count != null && produced >= rule.count) return false
            }
        }
        // 超出枚举上限：无法可靠判断是否已结束 → 保守纳入
        return true
    }

    /** 第 period 个周期里的候选日期（升序、已按 BYSETPOS 选好）。 */
    private fun candidates(rule: Rule, anchor: LocalDate, period: Int): List<LocalDate>? {
        var list: List<LocalDate> = when (rule.freq) {
            "DAILY" -> {
                val d = anchor.plusDays(period.toLong() * rule.interval)
                if (matchesByFilters(rule, d, allowOrdinal = false)) listOf(d) else emptyList()
            }
            "WEEKLY" -> {
                val weekStart = anchor.with(TemporalAdjusters.previousOrSame(rule.wkst))
                    .plusWeeks(period.toLong() * rule.interval)
                val days = if (rule.byDay.isEmpty()) listOf(anchor.dayOfWeek)
                else rule.byDay.map { it.second }.distinct()
                days.map { weekStart.with(TemporalAdjusters.nextOrSame(it)) }
                    .filter { !it.isBefore(anchor) }
                    .filter { rule.byMonth.isEmpty() || it.monthValue in rule.byMonth }
                    .sorted()
            }
            "MONTHLY" -> {
                val ym = YearMonth.from(anchor).plusMonths(period.toLong() * rule.interval)
                if (rule.byMonth.isNotEmpty() && ym.monthValue !in rule.byMonth) emptyList()
                else datesInMonth(ym, anchor, rule, yearly = false)
            }
            "YEARLY" -> {
                val year = (anchor.year + period * rule.interval.toLong()).toInt()
                val months = if (rule.byMonth.isEmpty()) listOf(anchor.monthValue) else rule.byMonth.distinct().sorted()
                val out = ArrayList<LocalDate>()
                for (m in months) {
                    val ym = YearMonth.of(year, m)
                    if (rule.byDay.isEmpty() && rule.byMonthDay.isEmpty() && m == anchor.monthValue) {
                        out.add(ym.atDay(minOf(anchor.dayOfMonth, ym.lengthOfMonth())))
                    } else {
                        out.addAll(datesInMonth(ym, anchor, rule, yearly = true))
                    }
                }
                out.sorted()
            }
            else -> return null
        }
        if (rule.bySetPos.isNotEmpty() && list.isNotEmpty()) {
            list = rule.bySetPos.mapNotNull { pos ->
                val idx = if (pos > 0) pos - 1 else list.size + pos
                list.getOrNull(idx)
            }.distinct().sorted()
        }
        return list
    }

    private fun matchesByFilters(rule: Rule, d: LocalDate, allowOrdinal: Boolean): Boolean {
        if (rule.byMonth.isNotEmpty() && d.monthValue !in rule.byMonth) return false
        if (rule.byMonthDay.isNotEmpty() && !monthDayMatches(rule.byMonthDay, d)) return false
        if (rule.byDay.isNotEmpty() && rule.byDay.none { it.first == null && it.second == d.dayOfWeek }) return false
        return true
    }

    private fun monthDayMatches(days: List<Int>, d: LocalDate): Boolean {
        val len = d.lengthOfMonth()
        for (x in days) {
            val day = if (x > 0) x else len + 1 + x
            if (day == d.dayOfMonth) return true
        }
        return false
    }

    private fun datesInMonth(ym: YearMonth, anchor: LocalDate, rule: Rule, yearly: Boolean): List<LocalDate> {
        val len = ym.lengthOfMonth()
        val out = ArrayList<LocalDate>()
        if (rule.byMonthDay.isNotEmpty()) {
            for (x in rule.byMonthDay) {
                val day = if (x > 0) x else len + 1 + x
                if (day < 1 || day > len) continue
                val d = ym.atDay(day)
                if (rule.byDay.isNotEmpty()) {
                    // 月度/年度里 BYDAY 与 BYMONTHDAY 同时出现：一般是「过滤」含义；带序号时按序号匹配该月
                    if (rule.byDay.none { matchesDayToken(it, d, ym) }) continue
                }
                out.add(d)
            }
        } else if (rule.byDay.isNotEmpty()) {
            for (token in rule.byDay) {
                val (ord, dow) = token
                val matching = (1..len).map { ym.atDay(it) }.filter { it.dayOfWeek == dow }
                if (ord == null) {
                    out.addAll(matching)
                } else if (ord > 0) {
                    matching.getOrNull(ord - 1)?.let { out.add(it) }
                } else {
                    matching.getOrNull(matching.size + ord)?.let { out.add(it) }
                }
            }
        } else {
            val day = if (yearly) minOf(anchor.dayOfMonth, len) else minOf(anchor.dayOfMonth, len)
            out.add(ym.atDay(day))
        }
        return out.distinct().sorted()
    }

    private fun matchesDayToken(token: Pair<Int?, DayOfWeek>, d: LocalDate, ym: YearMonth): Boolean {
        if (token.second != d.dayOfWeek) return false
        val ord = token.first ?: return true
        val matching = (1..ym.lengthOfMonth()).map { ym.atDay(it) }.filter { it.dayOfWeek == token.second }
        val target = if (ord > 0) matching.getOrNull(ord - 1) else matching.getOrNull(matching.size + ord)
        return target == d
    }

    /**
     * 把一条纳入的系统日历事件转成可同步内容。字段不合法/超长 → 返回 null（调用方计「跳过」并提示），
     * 绝不静默截断变形。
     */
    fun toContent(event: ExternalCalendarEvent, ownerDevice: String): TodoContent? {
        val title = event.title.trim().ifEmpty { "（无标题）" }
        val allDay = event.allDay
        val rawStart = event.startMillis
        // 统一全天日期口径：逻辑日期的 UTC 零点（个别厂商/鸿蒙写本地零点也认）。
        val start = if (allDay) AllDayDates.utcStart(rawStart) else rawStart
        val rrule = event.rrule?.trim()?.takeIf { it.isNotEmpty() }
        val rawDuration = event.durationRaw?.trim()?.takeIf { it.isNotEmpty() }
        val durationMinutes: Int = when {
            allDay -> {
                val end = event.endMillis ?: 0L
                val ms = if (end > rawStart) end - rawStart else (parseRfcDurationMillis(rawDuration) ?: DAY_MILLIS)
                val mins = (ms / 60_000L).coerceAtLeast(1L)
                mins.coerceAtMost(SyncLimits.MAX_DURATION_MINUTES.toLong()).toInt()
            }
            rrule != null -> {
                val ms = parseRfcDurationMillis(rawDuration)
                    ?: (event.endMillis?.takeIf { it > rawStart }?.let { it - rawStart } ?: DEFAULT_DURATION_MINUTES * 60_000L)
                (ms / 60_000L).coerceAtLeast(1L).coerceAtMost(SyncLimits.MAX_DURATION_MINUTES.toLong()).toInt()
            }
            else -> {
                val end = event.endMillis ?: 0L
                val ms = if (end > rawStart) end - rawStart else (parseRfcDurationMillis(rawDuration) ?: 60_000L)
                (ms / 60_000L).coerceAtLeast(1L).coerceAtMost(SyncLimits.MAX_DURATION_MINUTES.toLong()).toInt()
            }
        }
        val content = TodoContent(
            title = title,
            startMillis = start,
            durationMinutes = durationMinutes,
            note = event.description?.trim()?.takeIf { it.isNotEmpty() },
            repeat = "NONE",
            present = true,
            kind = TodoContent.KIND_CALENDAR,
            allDay = allDay,
            location = event.location?.takeIf { it.isNotEmpty() },
            rrule = rrule,
            durationRaw = if (rrule != null || rawDuration != null) rawDuration else null,
            readOnly = event.maybeAttendees,
            ownerDevice = ownerDevice
        ).normalized()
        if (SyncValidate.content(content) != null) return null
        return content
    }

    /** 两次扫描内容比较用：忽略归属设备（避免远程应用后本地扫描又回写回声版本）。 */
    fun sameVisible(a: TodoContent, b: TodoContent): Boolean = a.sameSyncedFields(b) && a.present == b.present

    /**
     * 本机映射的稳定「原件指纹」：本机 eventId 变了（系统重建事件）时，用 日历 + 标题 + 开始 + 全天 + 原始重复
     * 重新认回同一个同步号。只在 oldEventId 已经不存在时才用，不做模糊匹配。
     */
    fun originKey(event: ExternalCalendarEvent): String {
        // 不再把 endMillis 放进来：只改时长（DTEND 变）又换了 eventId 时，仍应能按同一原件重认。
        // DURATION 是原始规则的稳定部分，保留；标题/开始/全天/规则/日历都不变才算「同一个原件」。
        val raw = listOf(
            event.calendarId.toString(), event.startMillis.toString(), if (event.allDay) "1" else "0",
            event.title.trim(), event.rrule?.trim().orEmpty(), event.durationRaw?.trim().orEmpty()
        ).joinToString("\u0000")
        return SyncDigest.sha256Hex(raw.toByteArray(Charsets.UTF_8))
    }

    /** 判断一条事件是不是只读记录时用的保守口径：有参会人 / 不确定 / 上次已标只读，任一为真即只读。 */
    fun readOnlyRecord(liveMaybeAttendees: Boolean, currentReadOnly: Boolean): Boolean =
        liveMaybeAttendees || currentReadOnly

    /** 「同步日程」镜像读回来与版本内容比较：镜像不带参会人/归属，只比用户可见字段。 */
    fun sameMirrorContent(actual: TodoContent, desired: TodoContent): Boolean =
        actual.copy(ownerDevice = "", readOnly = false).normalized() ==
            desired.copy(ownerDevice = "", readOnly = false).normalized()
}

/**
 * 本机扫描 → 要不要生成新版本的**纯决策**（B4 / B8）。
 *
 * 旧实现「所有 mirror 一律不发版本」是错的：无参会人（readOnly=false）的镜像本地改/删也是用户的编辑，
 * 必须生成版本让归属设备写回原件；只有 readOnly=true（有参会人/不确定）的记录才单向，且只允许**真实
 * ownerDevice == 本机** 的那一端发布改动（同账号两端各有只读原件时，只有一端是 owner，另一端不发布，
 * 不会 A→B→A 互相振铃）。归属严格看内容里的 ownerDevice，不能用 map.ownerLocal 常量 true。
 */
object CalendarCapturePolicy {
    enum class Action {
        EMIT_UPDATE, EMIT_TOMBSTONE, SKIP_UNCHANGED, SKIP_CONFLICT, SKIP_PENDING_REMOTE, SKIP_READONLY_NON_OWNER,
        /** 合并视图的 head 已经是墓碑（present=false），但本机旧事件/镜像还没删掉 → 绝不复活，等 reconcile 重试删除。 */
        SKIP_PENDING_DELETE
    }

    fun decide(
        localDeviceId: String,
        isReadOnlyRecord: Boolean,
        ownerDevice: String,
        livePresent: Boolean,
        headPresent: Boolean,
        headConflict: Boolean,
        pendingRemote: Boolean,
        unchanged: Boolean,
        /** head 是墓碑（有版本、最新 head present=false）——注意与「还没有任何版本」不同（后者 headPresent=false 且这里 false）。 */
        headTombstone: Boolean = false
    ): Action {
        if (headConflict) return Action.SKIP_CONFLICT
        if (headTombstone) {
            // 远端/合并结果的墓碑还没落成本机删除（删除失败、pending、或崩溃在合并后删除前）：
            // 本地旧事件/镜像还在也不能把它当成「本地新改动」发新版本把删除复活；也不能改 owner/重新 insert。
            return if (livePresent) Action.SKIP_PENDING_DELETE else Action.SKIP_UNCHANGED
        }
        val owner = ownerDevice.ifEmpty { localDeviceId }
        if (isReadOnlyRecord) {
            // 只读：仅真实归属设备发布；非归属（包括同账号另一端的只读原件/镜像）一律不产版本
            if (owner != localDeviceId) return Action.SKIP_READONLY_NON_OWNER
            if (!livePresent) return if (headPresent) Action.EMIT_TOMBSTONE else Action.SKIP_UNCHANGED
            return if (unchanged) Action.SKIP_UNCHANGED else Action.EMIT_UPDATE
        }
        // 可编辑（含无参会人的镜像）：远端结果还没写回前，别把旧本地内容当成新改动反盖 → pendingRemote
        if (pendingRemote) return Action.SKIP_PENDING_REMOTE
        if (!livePresent) return if (headPresent) Action.EMIT_TOMBSTONE else Action.SKIP_UNCHANGED
        return if (unchanged) Action.SKIP_UNCHANGED else Action.EMIT_UPDATE
    }
}

/**
 * 合并结论 → 本机落库动作的**纯决策**（B2 / B4 / B5 / B6）。
 * 冲突未选（有 base/无 base）时任何原件/镜像都不改不删；只读原件绝不写回；本机原件被改成超长/不合法
 * （localValid=false）时不得用旧值反盖，留给 capture 计数、用户修正后再处理；查询不可用（lookupAvailable=false）
 * 时不能当 missing 去删。
 */
object CalendarApplyPolicy {
    enum class Action {
        SKIP_CONFLICT, SKIP_READONLY, SKIP_UNAVAILABLE, SKIP_INVALID_LOCAL, SKIP_MISSING,
        /** 本机原件已被删，但对端在冲突里明确选了覆盖本机墓碑的活版本 → 按这个活版本重建原件。 */
        RESTORE_ORIGINAL,
        APPLY_ORIGINAL, APPLY_MIRROR, DELETE_ORIGINAL, DELETE_MIRROR
    }

    fun decide(
        conflict: Boolean,
        desiredPresent: Boolean,
        rowOwnerLocal: Boolean,
        desiredReadOnly: Boolean,
        lookupAvailable: Boolean,
        existingLocal: Boolean,
        localValid: Boolean,
        resolvedLiveReplacesLocalTombstone: Boolean = false
    ): Action {
        if (conflict) return Action.SKIP_CONFLICT
        if (!lookupAvailable && (rowOwnerLocal || desiredPresent)) return Action.SKIP_UNAVAILABLE
        if (rowOwnerLocal) {
            if (desiredPresent) {
                if (desiredReadOnly) return Action.SKIP_READONLY
                if (!existingLocal) {
                    return if (resolvedLiveReplacesLocalTombstone) Action.RESTORE_ORIGINAL else Action.SKIP_MISSING
                }
                if (!localValid) return Action.SKIP_INVALID_LOCAL
                return Action.APPLY_ORIGINAL
            }
            if (desiredReadOnly) return Action.SKIP_READONLY
            if (!existingLocal) return Action.SKIP_MISSING
            return Action.DELETE_ORIGINAL
        }
        // 镜像（同步日程里的副本）
        if (desiredPresent) {
            if (existingLocal && !localValid) return Action.SKIP_INVALID_LOCAL
            return Action.APPLY_MIRROR
        }
        if (!existingLocal) return Action.SKIP_MISSING
        return Action.DELETE_MIRROR
    }
}

/** 冲突页 / 列表里把 RRULE 说成人话（不展示原始 RRULE 天书）。 */
object CalendarText {
    private val WEEK = mapOf(
        "MO" to "周一", "TU" to "周二", "WE" to "周三", "TH" to "周四", "FR" to "周五", "SA" to "周六", "SU" to "周日"
    )

    fun repeatLabel(rrule: String?): String {
        val text = rrule?.trim().orEmpty()
        if (text.isEmpty()) return "不重复"
        val body = text.lineSequence().firstOrNull { it.isNotBlank() }?.trim()?.removePrefix("RRULE:") ?: return "按原规则重复"
        val parts = HashMap<String, String>()
        for (p in body.split(';')) {
            val i = p.indexOf('=')
            if (i > 0) parts[p.substring(0, i).trim().uppercase()] = p.substring(i + 1).trim()
        }
        val freq = parts["FREQ"]?.uppercase() ?: return "按原规则重复"
        val interval = parts["INTERVAL"]?.toIntOrNull() ?: 1
        val unit = when (freq) {
            "DAILY" -> "天"
            "WEEKLY" -> "周"
            "MONTHLY" -> "月"
            "YEARLY" -> "年"
            else -> return "按原规则重复"
        }
        val sb = StringBuilder()
        sb.append(if (interval <= 1) "每$unit" else "每 $interval $unit")
        parts["BYDAY"]?.let { raw ->
            val days = raw.split(',').mapNotNull { token ->
                val m = Regex("^([+-]?\\d+)?(MO|TU|WE|TH|FR|SA|SU)$").matchEntire(token.trim().uppercase()) ?: return@mapNotNull null
                val name = WEEK[m.groupValues[2]] ?: return@mapNotNull null
                val ord = m.groupValues[1].toIntOrNull()
                if (ord == null) name else "第 ${if (ord > 0) "${ord} 个" else "${-ord} 个"}${name.removePrefix("周")}"
            }
            if (days.isNotEmpty()) sb.append("（").append(days.joinToString("、")).append("）")
        }
        parts["BYMONTHDAY"]?.let { raw ->
            val days = raw.split(',').mapNotNull { it.trim().toIntOrNull() }
            if (days.isNotEmpty()) {
                sb.append("，每月 ").append(days.joinToString("、") { if (it > 0) "$it 日" else "倒数第 ${-it} 天" })
            }
        }
        parts["BYMONTH"]?.let { raw ->
            val months = raw.split(',').mapNotNull { it.trim().toIntOrNull() }
            if (months.isNotEmpty()) sb.append("，").append(months.joinToString("、") { "$it 月" })
        }
        parts["COUNT"]?.toIntOrNull()?.let { sb.append("，共 $it 次") }
        parts["UNTIL"]?.let { appendUntil(sb, it) }
        return sb.toString()
    }

    private fun appendUntil(sb: StringBuilder, raw: String) {
        val u = raw.trim().uppercase()
        if (u.length >= 8 && u.substring(0, 8).all { it.isDigit() }) {
            sb.append("，到 ").append(u.substring(0, 4)).append('-').append(u.substring(4, 6)).append('-')
                .append(u.substring(6, 8)).append(" 为止")
        } else {
            sb.append("，有结束日期")
        }
    }
}
