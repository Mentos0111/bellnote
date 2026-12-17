package com.bellnote.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.DayOfWeek
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZoneOffset

/**
 * 同步范围可选（仅 Bellnote / 系统日历全部待办）的纯 JVM 测试：
 * 模型扩展、快照 v1 兼容、配对码带范围、范围过滤（全天/跨天/重复/边界）、字段校验、只读策略。
 */
class SyncScopeTest {

    private val devA = "a".repeat(32)
    private val devB = "b".repeat(32)
    private val id1 = "1".repeat(32)
    private val id2 = "2".repeat(32)
    private val zone: ZoneId = ZoneId.of("Asia/Shanghai")
    private val today: LocalDate = LocalDate.of(2026, 12, 17)
    private val todayStart: Long = today.atStartOfDay(zone).toInstant().toEpochMilli()
    private val hour = 3_600_000L
    private val start = 1_800_000_000_000L

    private fun bellnote(id: String = id1, title: String = "写周报", seq: Long = 1L, device: String = devA) =
        SyncVersion(id, device, seq, mapOf(device to seq), TodoContent(title, start, 30, "备注", "NONE", true).normalized())

    private fun calendarEvent(
        eventId: Long = 10,
        title: String = "测试日程",
        startMillis: Long,
        endMillis: Long? = startMillis + 3600_000L,
        allDay: Boolean = false,
        location: String? = "A 教室",
        description: String? = "带资料",
        rrule: String? = null,
        durationRaw: String? = null,
        hasAttendees: Boolean = false
    ) = ExternalCalendarEvent(
        eventId, 100L, title, startMillis, endMillis, allDay, location, description, rrule, durationRaw, hasAttendees
    )

    private fun calendarContent(
        id: String = id1,
        title: String = "测试日程",
        owner: String = devA,
        readOnly: Boolean = true,
        seq: Long = 1L,
        device: String = devA
    ): SyncVersion {
        val c = TodoContent(
            title, start, 60, "带资料", "NONE", true,
            kind = TodoContent.KIND_CALENDAR,
            allDay = false,
            location = "A 教室",
            rrule = "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE;UNTIL=20271231T235959Z",
            durationRaw = "PT1H",
            readOnly = readOnly,
            ownerDevice = owner
        ).normalized()
        return SyncVersion(id, device, seq, mapOf(device to seq), c)
    }

    // ---------------- 模型 / 快照兼容 ----------------

    @Test
    fun bellnoteOnlySnapshotStaysFormatV1AndRoundTrips() {
        val versions = listOf(bellnote())
        val bytes = SyncSnapshot.encode(versions)
        assertEquals(1, SyncSnapshot.formatVersionOf(bytes))
        assertEquals(versions, SyncSnapshot.decode(bytes))
    }

    @Test
    fun calendarSnapshotUsesV2AndKeepsAllExtendedFields() {
        val legacy = bellnote()
        val cal = calendarContent(id = id2, device = devB)
        val bytes = SyncSnapshot.encode(listOf(legacy, cal))
        assertEquals(2, SyncSnapshot.formatVersionOf(bytes))
        val decoded = SyncSnapshot.decode(bytes)
        assertEquals(listOf(legacy, cal), decoded)
        val c = decoded.first { it.content.isCalendar }.content
        assertEquals("A 教室", c.location)
        assertEquals("FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE;UNTIL=20271231T235959Z", c.rrule)
        assertEquals("PT1H", c.durationRaw)
        assertEquals("带资料", c.note)
        assertTrue(c.readOnly)
        assertEquals(devA, c.ownerDevice)
    }

    @Test
    fun calendarAllDayAndTombstoneRoundTrip() {
        val content = TodoContent(
            "全天活动", start, 1440, null, "NONE", true,
            kind = TodoContent.KIND_CALENDAR, allDay = true, location = null, rrule = null,
            durationRaw = null, readOnly = false, ownerDevice = devB
        ).normalized()
        val tomb = Tombstone.of(content)
        assertEquals(TodoContent.KIND_CALENDAR, tomb.kind)
        assertTrue(tomb.allDay)
        assertFalse(tomb.present)
        // 日历的重复规则随墓碑保留；大备注仍丢弃
        val withRepeat = Tombstone.of(calendarContent().content)
        assertEquals(TodoContent.KIND_CALENDAR, withRepeat.kind)
        assertEquals("FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE;UNTIL=20271231T235959Z", withRepeat.rrule)
        assertNull(withRepeat.note)
        assertEquals(devA, withRepeat.ownerDevice)
        val decoded = SyncSnapshot.decode(SyncSnapshot.encode(listOf(SyncVersion(id1, devB, 1, mapOf(devB to 1), tomb))))
        assertEquals(tomb, decoded[0].content)
    }

    @Test
    fun validationRejectsOversizedOrInvalidCalendarFields() {
        fun code(c: TodoContent) = SyncValidate.content(c)
        val base = calendarContent().content
        assertEquals("bad-title", code(base.copy(title = "x".repeat(SyncLimits.MAX_TITLE_CHARS + 1))))
        assertEquals("bad-note", code(base.copy(note = "x".repeat(SyncLimits.MAX_NOTE_CHARS + 1))))
        assertEquals("bad-location", code(base.copy(location = "x".repeat(SyncLimits.MAX_LOCATION_CHARS + 1))))
        assertEquals("bad-rrule", code(base.copy(rrule = "x".repeat(SyncLimits.MAX_RRULE_CHARS + 1))))
        assertEquals("bad-duration-raw", code(base.copy(durationRaw = "x".repeat(SyncLimits.MAX_DURATION_RAW_CHARS + 1))))
        assertEquals("bad-owner", code(base.copy(ownerDevice = "not-hex")))
        assertEquals("bad-kind", code(base.copy(kind = "weird")))
        assertEquals("bad-kind", code(TodoContent("待办", start, 30, null, "NONE", true, location = "不该有")))
        assertNull(code(base.copy(location = "x".repeat(SyncLimits.MAX_LOCATION_CHARS))))
        assertNull(code(TodoContent("普通待办", start, 30, null, "NONE", true, "bellnote")))
        // 日历标题超长在扫描转换时整条跳过（不是截断）
        assertNull(CalendarScope.toContent(calendarEvent(startMillis = todayStart, title = "x".repeat(201)), devA))
    }

    // ---------------- 配对码带范围 ----------------

    @Test
    fun pairCodeCarriesScopeAndDefaultIsBellnote() {
        val bell = PairCode.newSpace("https://ntfy.sh")
        assertEquals(SyncScope.BELLNOTE, bell.scope)
        assertEquals(SyncScope.BELLNOTE, PairCode.decode(PairCode.encode(bell)).scope)

        val all = PairCode.newSpace("https://ntfy.sh", scope = SyncScope.ALL_CALENDAR)
        val decoded = PairCode.decode(PairCode.encode(all))
        assertEquals(SyncScope.ALL_CALENDAR, decoded.scope)
        assertEquals(all.spaceId, decoded.spaceId)
        assertEquals(all.topic, decoded.topic)
        assertEquals(all.keyBase64, decoded.keyBase64)
    }

    @Test
    fun bellnotePairCodeStaysV1WhileCalendarUsesV2() {
        fun versionByte(space: SyncSpace): Int {
            val code = PairCode.encode(space).removePrefix(PairCode.PREFIX)
            val pad = (4 - code.length % 4) % 4
            val bytes = java.util.Base64.getUrlDecoder().decode(code + "=".repeat(pad))
            return bytes[4].toInt() and 0xFF
        }
        val bell = PairCode.newSpace("https://ntfy.sh")
        assertEquals(PairCode.FORMAT_VERSION, versionByte(bell))
        assertEquals(PairCode.FORMAT_VERSION_V2, versionByte(PairCode.newSpace("https://ntfy.sh", scope = SyncScope.ALL_CALENDAR)))
    }

    @Test
    fun oldV1PairCodeDecodesAsBellnote() {
        val space = PairCode.newSpace("https://ntfy.sh")
        val old = space.copy(scope = SyncScope.ALL_CALENDAR)
        // 把 ALL_CALENDAR 的 v2 码的版本字节改回 1 + 去掉范围字节，重算 CRC：等价旧版 v1 码
        val code = PairCode.encode(old).removePrefix(PairCode.PREFIX)
        val pad = (4 - code.length % 4) % 4
        val raw = java.util.Base64.getUrlDecoder().decode(code + "=".repeat(pad))
        val payload = raw.copyOfRange(0, raw.size - 4)
        val v1 = ByteArray(payload.size - 1)
        System.arraycopy(payload, 0, v1, 0, payload.size - 1)
        v1[4] = 1
        val crc = java.util.zip.CRC32().apply { update(v1) }.value
        val out = ByteArray(v1.size + 4)
        System.arraycopy(v1, 0, out, 0, v1.size)
        out[v1.size] = (crc ushr 24).toByte()
        out[v1.size + 1] = (crc ushr 16).toByte()
        out[v1.size + 2] = (crc ushr 8).toByte()
        out[v1.size + 3] = crc.toByte()
        val legacy = PairCode.PREFIX + java.util.Base64.getUrlEncoder().withoutPadding().encodeToString(out)
        assertEquals(SyncScope.BELLNOTE, PairCode.decode(legacy).scope)
    }

    // ---------------- 范围过滤 ----------------

    @Test
    fun timedEventsIncludeOnlyNotEndedSinceTodayLocalMidnight() {
        fun inc(startMillis: Long, endMillis: Long?) =
            CalendarScope.include(calendarEvent(startMillis = startMillis, endMillis = endMillis), todayStart, zone)

        // 昨天就结束的 → 不纳入
        assertFalse(inc(todayStart - 5 * hour, todayStart - hour))
        // 结束时间恰好是今天零点（已结束）→ 不纳入
        assertFalse(inc(todayStart - hour, todayStart))
        // 结束时间比今天零点晚 1 毫秒 → 纳入（跨天/进行中）
        assertTrue(inc(todayStart - hour, todayStart + 1))
        // 进行中（昨天开始今天还没结束）→ 纳入
        assertTrue(inc(todayStart - 10 * hour, todayStart + 2 * hour))
        // 今天零点整开始 → 纳入
        assertTrue(inc(todayStart, todayStart + hour))
        // 未来开始 → 纳入
        assertTrue(inc(todayStart + 3 * 24 * hour, todayStart + 3 * 24 * hour + hour))
    }

    @Test
    fun missingEndUsesDurationOrStartMoment() {
        fun inc(startMillis: Long, end: Long?, dur: String? = null) =
            CalendarScope.include(calendarEvent(startMillis = startMillis, endMillis = end, durationRaw = dur), todayStart, zone)
        // 昨天开始、没有结束也没有时长 → 当作零长度，不纳入
        assertFalse(inc(todayStart - hour, null))
        assertFalse(inc(todayStart - hour, 0L))
        // 今天零点整的零长度点 → 纳入
        assertTrue(inc(todayStart, null))
        // 昨天开始但带了 DURATION 还没结束 → 纳入
        assertTrue(inc(todayStart - hour, null, "PT2H"))
        assertTrue(inc(todayStart - hour, 0L, "P1D"))
    }

    @Test
    fun allDayEventsUseLocalDayBoundaries() {
        fun utcMidnight(d: LocalDate) = d.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
        fun inc(s: LocalDate, e: LocalDate?) = CalendarScope.include(
            calendarEvent(startMillis = utcMidnight(s), endMillis = e?.let { utcMidnight(it) }, allDay = true), todayStart, zone
        )
        // 昨天一整天的全天日程：结束是今天零点（不含）→ 已结束 → 不纳入
        assertFalse(inc(today.minusDays(1), today))
        // 今天的全天 → 纳入
        assertTrue(inc(today, today.plusDays(1)))
        // 跨天（昨天到明天，不含明天）→ 今天还在 → 纳入
        assertTrue(inc(today.minusDays(1), today.plusDays(1)))
        // 未来全天 → 纳入
        assertTrue(inc(today.plusDays(3), today.plusDays(4)))
        // 没有 DTEND 的全天：按 DURATION 或至少 1 天
        assertTrue(
            CalendarScope.include(
                calendarEvent(startMillis = todayStart, endMillis = null, allDay = true, durationRaw = "P1D"), todayStart, zone
            )
        )
        assertFalse(
            CalendarScope.include(
                calendarEvent(startMillis = utcMidnight(today.minusDays(2)), endMillis = null, allDay = true), todayStart, zone
            )
        )
    }

    private fun rruleRelevant(rrule: String, dtstart: Long) = CalendarScope.include(
        calendarEvent(startMillis = dtstart, endMillis = null, rrule = rrule, durationRaw = "PT1H"), todayStart, zone
    )

    @Test
    fun recurringInfiniteAndFutureSeriesAreIncluded() {
        val old = today.minusYears(3).atTime(9, 0).atZone(zone).toInstant().toEpochMilli()
        assertTrue(rruleRelevant("FREQ=WEEKLY;BYDAY=MO,WE,FR", old))
        assertTrue(rruleRelevant("FREQ=DAILY;INTERVAL=2", old))
        // 工作日自定义规则、带结束日期在未来 → 纳入
        assertTrue(rruleRelevant("FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;UNTIL=20271231T235959Z", old))
        // 月度：每月最后一个工作日（BYSETPOS=-1;BYDAY=MO..FR）→ 无限 → 纳入
        assertTrue(rruleRelevant("FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1", old))
        // 未来才开始的长系列 → 纳入
        assertTrue(rruleRelevant("FREQ=DAILY;COUNT=10", today.plusDays(2).atTime(9, 0).atZone(zone).toInstant().toEpochMilli()))
        // 带 RRULE: 前缀也认
        assertTrue(rruleRelevant("RRULE:FREQ=DAILY", old))
    }

    @Test
    fun recurringEndedSeriesAreExcludedButNotOnesStillOngoing() {
        val old = today.minusYears(3).atTime(9, 0).atZone(zone).toInstant().toEpochMilli()
        // 多年以前就结束的（UNTIL 已过）→ 不纳入
        assertFalse(rruleRelevant("FREQ=DAILY;UNTIL=20190101T000000Z", old))
        assertFalse(rruleRelevant("FREQ=WEEKLY;BYDAY=MO,WE;UNTIL=20200101", old))
        // COUNT 用完了 → 不纳入
        assertFalse(rruleRelevant("FREQ=DAILY;COUNT=5", old))
        assertFalse(rruleRelevant("FREQ=DAILY;COUNT=1000", today.minusDays(2000).atTime(9, 0).atZone(zone).toInstant().toEpochMilli()))
        // COUNT 还没用完（跨到今天之后）→ 纳入
        assertTrue(rruleRelevant("FREQ=DAILY;COUNT=1000", today.minusDays(30).atTime(9, 0).atZone(zone).toInstant().toEpochMilli()))
        // 工作日规则：COUNT=30 从 3 周前 → 跨过今天 → 纳入
        assertTrue(rruleRelevant("FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;COUNT=30", today.minusDays(21).atTime(9, 0).atZone(zone).toInstant().toEpochMilli()))
        // 月度 BYDAY 带序号：最后一周的周二，START 很早 + COUNT=2 → 已结束
        assertFalse(rruleRelevant("FREQ=MONTHLY;BYDAY=-1TU;COUNT=2", today.minusYears(2).atTime(9, 0).atZone(zone).toInstant().toEpochMilli()))
    }

    @Test
    fun recurringOccurrenceStillRunningTodayCounts() {
        // 昨天 23:00 开始、2 小时长、每天重复 → 昨天那次到 01:00 今天，仍在进行 → 纳入
        val y = today.minusDays(1).atTime(23, 0).atZone(zone).toInstant().toEpochMilli()
        val ev = calendarEvent(startMillis = y, endMillis = null, rrule = "FREQ=DAILY;COUNT=2", durationRaw = "PT2H")
        assertTrue(CalendarScope.include(ev, todayStart, zone))
        // 同一系列时长 30 分钟 → 昨天那次已结束，下一次是今晚 23:00 → 仍纳入
        val shortEv = ev.copy(durationRaw = "PT30M")
        assertTrue(CalendarScope.include(shortEv, todayStart, zone))
        // 同样 30 分钟但 COUNT=1 → 昨天那次已经结束 → 不纳入
        assertFalse(CalendarScope.include(shortEv.copy(rrule = "FREQ=DAILY;COUNT=1"), todayStart, zone))
    }

    @Test
    fun unparseableRulesAreConservativelyIncluded() {
        val old = today.minusYears(5).atTime(9, 0).atZone(zone).toInstant().toEpochMilli()
        assertTrue(rruleRelevant("FREQ=HOURLY;COUNT=2", old))
        assertTrue(rruleRelevant("FREQ=WEEKLY;BYDAY=SOMETHING;COUNT=1", old))
        assertTrue(rruleRelevant("FREQ=DAILY;INTERVAL=0", old))
        assertTrue(CalendarScope.include(calendarEvent(startMillis = old, rrule = "garbage"), todayStart, zone))
    }

    @Test
    fun parserHandlesDurationAndWeekdayNames() {
        assertEquals(86_400_000L, CalendarScope.parseRfcDurationMillis("P1D"))
        assertEquals(90 * 60_000L, CalendarScope.parseRfcDurationMillis("PT1H30M"))
        assertEquals(7 * 86_400_000L, CalendarScope.parseRfcDurationMillis("P1W"))
        assertEquals(26 * 3_600_000L, CalendarScope.parseRfcDurationMillis("P1DT2H"))
        assertNull(CalendarScope.parseRfcDurationMillis("P"))
        assertNull(CalendarScope.parseRfcDurationMillis("-PT1H"))
        assertEquals(DayOfWeek.MONDAY, DayOfWeek.valueOf("MONDAY"))
    }

    // ---------------- 系统事件 → 同步内容 / 只读策略 ----------------

    @Test
    fun toContentKeepsRawRuleLocationAllDayNoteAndReadOnly() {
        val ev = calendarEvent(startMillis = todayStart, title = "  测试日程 ", location = " 地点 ", description = " 备注 ",
            rrule = "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE", durationRaw = "PT1H30M", hasAttendees = true)
        val c = CalendarScope.toContent(ev, devA)
        assertNotNull(c)
        c!!
        assertEquals(TodoContent.KIND_CALENDAR, c.kind)
        assertEquals("测试日程", c.title)
        assertEquals("地点", c.location)
        assertEquals("备注", c.note)
        assertEquals("FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE", c.rrule)
        assertEquals("PT1H30M", c.durationRaw)
        assertEquals(90, c.durationMinutes)
        assertTrue(c.readOnly)
        assertEquals(devA, c.ownerDevice)
        assertFalse(c.allDay)

        val allDay = CalendarScope.toContent(
            calendarEvent(startMillis = todayStart, endMillis = todayStart + 3 * 86_400_000L, allDay = true, rrule = null,
                durationRaw = null, hasAttendees = false), devA
        )!!
        assertTrue(allDay.allDay)
        assertEquals(3 * 1440, allDay.durationMinutes)
        assertFalse(allDay.readOnly)
        assertNull(allDay.rrule)
        assertEquals("（无标题）", CalendarScope.toContent(calendarEvent(startMillis = todayStart, title = "   "), devA)!!.title)
        // 地点/备注超长 → null（跳过并计数，不截断）
        assertNull(CalendarScope.toContent(calendarEvent(startMillis = todayStart, location = "x".repeat(513)), devA))
        assertNull(CalendarScope.toContent(calendarEvent(startMillis = todayStart, description = "x".repeat(4097)), devA))
    }

    @Test
    fun capturePolicy_writableMirrorEditsEmitButReadOnlyNonOwnerNeverDoes() {
        // 无参会人镜像（readOnly=false）的本地改/删必须能生成版本（B4）
        assertEquals(CalendarCapturePolicy.Action.EMIT_UPDATE, CalendarCapturePolicy.decide(devB, false, devA, true, true, false, false, false))
        assertEquals(CalendarCapturePolicy.Action.EMIT_TOMBSTONE, CalendarCapturePolicy.decide(devB, false, devA, false, true, false, false, false))
        assertEquals(CalendarCapturePolicy.Action.SKIP_UNCHANGED, CalendarCapturePolicy.decide(devB, false, devA, true, true, false, false, true))
        // 只读 + 归属设备：正常发布自己的改动 / 删除
        assertEquals(CalendarCapturePolicy.Action.EMIT_UPDATE, CalendarCapturePolicy.decide(devA, true, devA, true, true, false, false, false))
        assertEquals(CalendarCapturePolicy.Action.EMIT_TOMBSTONE, CalendarCapturePolicy.decide(devA, true, devA, false, true, false, false, false))
        assertEquals(CalendarCapturePolicy.Action.SKIP_UNCHANGED, CalendarCapturePolicy.decide(devA, true, devA, true, true, false, false, true))
        // 只读 + 非归属（镜像 / 同账号另一端副本）：改、删都不产版本
        assertEquals(CalendarCapturePolicy.Action.SKIP_READONLY_NON_OWNER, CalendarCapturePolicy.decide(devB, true, devA, true, true, false, false, false))
        assertEquals(CalendarCapturePolicy.Action.SKIP_READONLY_NON_OWNER, CalendarCapturePolicy.decide(devB, true, devA, false, true, false, false, false))
        // 冲突未选：任何一端都不写
        assertEquals(CalendarCapturePolicy.Action.SKIP_CONFLICT, CalendarCapturePolicy.decide(devA, false, devA, true, true, true, false, false))
        assertEquals(CalendarCapturePolicy.Action.SKIP_CONFLICT, CalendarCapturePolicy.decide(devB, false, devA, true, true, true, false, false))
        // 远端 head 还没落库前，旧本地内容不能反盖（writable）
        assertEquals(CalendarCapturePolicy.Action.SKIP_PENDING_REMOTE, CalendarCapturePolicy.decide(devB, false, devA, true, true, false, true, false))
    }

    @Test
    fun capturePolicy_sameAccountTwoReadOnlyOriginalsDoNotPingPong() {
        // 两个设备各自扫描同一份账号里的含参会人原事件，都记为 ownerDevice=自己（各 1 条版本）；
        // 交换后合并视图按确定规则只认一个 owner（这里 devA）；之后 B（非归属）不再发布，不会 A→B→A 无限增版本。
        val a = calendarContent(id1, owner = devA, device = devA)
        val b = calendarContent(id1, owner = devB, device = devB)
        val merged = SyncLedger(listOf(a, b))
        val outcome = merged.outcome(id1)
        assertFalse(outcome.conflict)
        assertEquals(devA, outcome.content!!.ownerDevice)
        // A 是归属：本机内容与合并视图一致 → 不再发
        assertEquals(CalendarCapturePolicy.Action.SKIP_UNCHANGED, CalendarCapturePolicy.decide(devA, true, devA, true, true, false, false, true))
        // B 不是归属：即使它的本地副本内容/owner 不同，也不产版本（不漂移、不振铃）
        assertEquals(CalendarCapturePolicy.Action.SKIP_READONLY_NON_OWNER, CalendarCapturePolicy.decide(devB, true, devA, true, true, false, false, false))
        // 再多次合并/读视图，owner 始终是 devA（确定性，不随版本追加漂移）
        val again = SyncLedger(merged.all())
        assertEquals(devA, again.outcome(id1).content!!.ownerDevice)
        assertEquals(devA, again.outcome(id1).content!!.ownerDevice)
    }

    @Test
    fun applyPolicy_neverTouchesAnythingWhileConflictUnresolvedWithOrWithoutBase() {
        // 有 base 的冲突：desired=base（present），本机原件在 → 也绝不能在选前改写
        assertEquals(CalendarApplyPolicy.Action.SKIP_CONFLICT, CalendarApplyPolicy.decide(true, true, true, false, true, true, true))
        assertEquals(CalendarApplyPolicy.Action.SKIP_CONFLICT, CalendarApplyPolicy.decide(true, false, true, false, true, true, true))
        // 无 base 的冲突：outcome.content=null（不是真墓碑！）→ 选前不改不删原件/镜像
        assertEquals(CalendarApplyPolicy.Action.SKIP_CONFLICT, CalendarApplyPolicy.decide(true, false, true, false, true, true, true))
        assertEquals(CalendarApplyPolicy.Action.SKIP_CONFLICT, CalendarApplyPolicy.decide(true, false, false, false, true, true, true))
        assertEquals(CalendarApplyPolicy.Action.SKIP_CONFLICT, CalendarApplyPolicy.decide(true, true, false, false, true, true, true))
        // 选完后可能真的 delete（可双向、无只读、原件在）
        assertEquals(CalendarApplyPolicy.Action.DELETE_ORIGINAL, CalendarApplyPolicy.decide(false, false, true, false, true, true, true))
        assertEquals(CalendarApplyPolicy.Action.DELETE_MIRROR, CalendarApplyPolicy.decide(false, false, false, false, true, true, true))
        assertEquals(CalendarApplyPolicy.Action.APPLY_ORIGINAL, CalendarApplyPolicy.decide(false, true, true, false, true, true, true))
        assertEquals(CalendarApplyPolicy.Action.APPLY_MIRROR, CalendarApplyPolicy.decide(false, true, false, false, true, true, true))
    }

    @Test
    fun applyPolicy_readOnlyNeverWritesBackAndInvalidLocalIsPreserved() {
        // 只读（有参会人 / 归属不确定）：present 或 tombstone 都不写回本机原件
        assertEquals(CalendarApplyPolicy.Action.SKIP_READONLY, CalendarApplyPolicy.decide(false, true, true, true, true, true, true))
        assertEquals(CalendarApplyPolicy.Action.SKIP_READONLY, CalendarApplyPolicy.decide(false, false, true, true, true, true, true))
        // B6：本机原件被改成超长/不合法（localValid=false）→ 不得用旧值反盖；镜像被改成不合法也不盖
        assertEquals(CalendarApplyPolicy.Action.SKIP_INVALID_LOCAL, CalendarApplyPolicy.decide(false, true, true, false, true, true, false))
        assertEquals(CalendarApplyPolicy.Action.SKIP_INVALID_LOCAL, CalendarApplyPolicy.decide(false, true, false, false, true, true, false))
        // B3：查询不可用（lookupAvailable=false）不能当 missing 去删/写
        assertEquals(CalendarApplyPolicy.Action.SKIP_UNAVAILABLE, CalendarApplyPolicy.decide(false, true, true, false, false, true, true))
        assertEquals(CalendarApplyPolicy.Action.SKIP_UNAVAILABLE, CalendarApplyPolicy.decide(false, false, true, false, false, true, true))
        assertEquals(CalendarApplyPolicy.Action.SKIP_UNAVAILABLE, CalendarApplyPolicy.decide(false, true, false, false, false, true, true))
        // 原件已经不在（本机用户删了）→ 不往用户账号里重建，等 capture 写墓碑
        assertEquals(CalendarApplyPolicy.Action.SKIP_MISSING, CalendarApplyPolicy.decide(false, true, true, false, true, false, true))
        assertEquals(CalendarApplyPolicy.Action.SKIP_MISSING, CalendarApplyPolicy.decide(false, false, true, false, true, false, true))
    }

    // ---------------- 合并 / 认领 / 冲突 ----------------

    @Test
    fun adoptionMatchesOnlySameKindWithExactTitleAndStart() {
        val cal = calendarContent(id1)
        val remoteBell = SyncVersion(id2, devB, 1, mapOf(devB to 1), TodoContent("测试日程", start, 60, null, "NONE", true))
        // local calendar vs remote bellnote同标题同开始 → 不认领（两条各自保留）
        val plan = ImportPlanner.plan(listOf(cal), listOf(id1 to cal.content), listOf(remoteBell), devA)
        assertTrue(plan.rekeys.isEmpty())
        assertTrue(plan.relabels.isEmpty())
        assertFalse(plan.outcomes.any { it.conflict })

        // 同 kind 同标题同开始 → 首次认领成规范 id（min）
        val remoteCal = calendarContent(id2, device = devB)
        val plan2 = ImportPlanner.plan(listOf(cal), listOf(id1 to cal.content), listOf(remoteCal), devA)
        assertEquals(id1, plan2.rekeys[id2] ?: plan2.relabels[id2])
        assertEquals(1, plan2.relabels.size)
    }

    @Test
    fun calendarHeadsDifferingOnlyByOwnerDeviceAreNotAConflictAndPickDeterministically() {
        val a = calendarContent(id1, owner = devA, device = devA)
        val b = calendarContent(id1, owner = devB, device = devB)
        val ledger = SyncLedger(listOf(a, b))
        val outcome = ledger.outcome(id1)
        assertFalse(outcome.conflict)
        assertEquals(devA, outcome.content!!.ownerDevice)
        // 反过来加入顺序一样
        val reversed = SyncLedger(listOf(b, a)).outcome(id1)
        assertFalse(reversed.conflict)
        assertEquals(devA, reversed.content!!.ownerDevice)
    }

    @Test
    fun calendarConcurrentEditsConflictKeepBothAndResolveConverges() {
        val a = calendarContent(id1, title = "版本甲", device = devA, owner = devA)
        val b = calendarContent(id1, title = "版本乙", device = devB, owner = devB, seq = 1)
        val ledger = SyncLedger(listOf(a, b))
        val outcome = ledger.outcome(id1)
        assertTrue(outcome.conflict)
        assertEquals(2, outcome.heads.size)
        assertTrue(outcome.heads.any { it.content.title == "版本甲" })
        assertTrue(outcome.heads.any { it.content.title == "版本乙" })
        val resolved = ledger.resolve(id1, b.key, devA, 5)
        assertEquals("版本乙", resolved.content.title)
        val after = SyncLedger(ledger.all())
        assertFalse(after.outcome(id1).conflict)
        assertEquals("版本乙", after.outcome(id1).content!!.title)
        assertTrue(after.outcome(id1).heads.single().content.readOnly)
    }

    @Test
    fun repeatLabelIsHumanReadableNotRawRrule() {
        val label = CalendarText.repeatLabel("FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE;COUNT=10")
        assertTrue(label.contains("每 2 周"))
        assertTrue(label.contains("周一"))
        assertTrue(label.contains("共 10 次"))
        assertFalse(label.contains("FREQ"))
        assertFalse(label.contains("RRULE"))
        val withUntil = CalendarText.repeatLabel("FREQ=DAILY;UNTIL=20271231T235959Z")
        assertTrue(withUntil.contains("每天"))
        assertTrue(withUntil.contains("2027-12-31"))
        assertEquals("不重复", CalendarText.repeatLabel(null))
        assertEquals("按原规则重复", CalendarText.repeatLabel("garbage"))
    }

    // ---------------- 审查返工 B1 / B5 / B7 ----------------

    @Test
    fun b1_savedPrefsFieldsRestoreAllScopeAndPairCodeStillCarriesIt() {
        val space = PairCode.newSpace("https://ntfy.sh", scope = SyncScope.ALL_CALENDAR)
        // 模拟 SyncPrefs.saveNewSpace 存下 server/spaceId/topic/key/scope.wire 五个原始字段
        val restored = SyncSpaceStore.restore(space.server, space.spaceId, space.topic, space.keyBase64, space.scope.wire)
        assertNotNull(restored)
        assertEquals(SyncScope.ALL_CALENDAR, restored!!.scope)
        val code = PairCode.encode(restored)
        // 新设备 decode 后必须仍是 all_calendar（B1 前这里会解码出 bellnote / v1）
        val onNewDevice = PairCode.decode(code)
        assertEquals(SyncScope.ALL_CALENDAR, onNewDevice.scope)
        assertEquals(space.spaceId, onNewDevice.spaceId)
        assertEquals(space.topic, onNewDevice.topic)
        // 旧 v1 码（仅 Bellnote）仍解成 bellnote；没存 scope 的旧字段也回退 bellnote
        val oldSpace = PairCode.newSpace("https://ntfy.sh")
        assertEquals(SyncScope.BELLNOTE, PairCode.decode(PairCode.encode(oldSpace)).scope)
        assertEquals(SyncScope.BELLNOTE, SyncSpaceStore.restore(space.server, space.spaceId, space.topic, space.keyBase64, null)!!.scope)
        assertNull(SyncSpaceStore.restore("", space.spaceId, space.topic, space.keyBase64, space.scope.wire))
    }

    @Test
    fun b5_unknownAttendeeStateIsTreatedAsReadOnlyAndOrganizerAloneIsNotEnough() {
        val unknown = calendarEvent(startMillis = todayStart, hasAttendees = false).copy(attendeesUnknown = true)
        assertTrue(unknown.maybeAttendees)
        val c = CalendarScope.toContent(unknown, devA)!!
        assertTrue(c.readOnly)
        // 没有参会人也「不确定」→ 只读 fail-closed；查询成功且确实没有 → 才可写
        val clear = calendarEvent(startMillis = todayStart, hasAttendees = false)
        assertFalse(clear.maybeAttendees)
        assertFalse(CalendarScope.toContent(clear, devA)!!.readOnly)
        // 保守只读记录即使 ownerDevice=本机，也只在本机是 owner 时可发布；非归属端一律 SKIP
        assertEquals(
            CalendarCapturePolicy.Action.SKIP_READONLY_NON_OWNER,
            CalendarCapturePolicy.decide(devB, true, devA, true, true, false, false, false)
        )
        // 已存的 readOnly=false 记录，后续 readOnly 变 true（Attendees 才可读）→ 视为只读升级（owner 可发新版本）
        assertTrue(CalendarScope.readOnlyRecord(liveMaybeAttendees = true, currentReadOnly = false))
        assertTrue(CalendarScope.readOnlyRecord(liveMaybeAttendees = false, currentReadOnly = true))
        assertFalse(CalendarScope.readOnlyRecord(liveMaybeAttendees = false, currentReadOnly = false))
    }

    @Test
    fun b7_longRunningMultiDayEventIsIncludedAndLongEndedOneIsExcluded() {
        // 3 天前开始、明天结束、无 RRULE 的普通事件 → 必须纳入（旧 SQL 只看 DTSTART>=today-2d 会漏）
        val longRunning = calendarEvent(
            startMillis = todayStart - 3 * 86_400_000L,
            endMillis = todayStart + 86_400_000L,
            allDay = false, rrule = null
        )
        assertTrue(CalendarScope.include(longRunning, todayStart, zone))
        // 同理，全天跨多天从 3 天前到明天 → 纳入
        val longAllDay = calendarEvent(
            startMillis = utcMidnightFor(today.minusDays(3)),
            endMillis = utcMidnightFor(today.plusDays(1)),
            allDay = true, rrule = null
        )
        assertTrue(CalendarScope.include(longAllDay, todayStart, zone))
        // 3 天前开始、昨天就结束的长事件 → 排除
        val longEnded = calendarEvent(
            startMillis = todayStart - 5 * 86_400_000L,
            endMillis = todayStart - 86_400_000L,
            allDay = false, rrule = null
        )
        assertFalse(CalendarScope.include(longEnded, todayStart, zone))
        // DURATION-only 的进行中事件（没有 DTEND）也按 DURATION 判未结束
        val durationOnly = calendarEvent(
            startMillis = todayStart - 3 * 86_400_000L, endMillis = null, allDay = false,
            durationRaw = "P4D"
        )
        assertTrue(CalendarScope.include(durationOnly, todayStart, zone))
    }

    private fun utcMidnightFor(d: LocalDate): Long = d.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()

    @Test
    fun originKeyIgnoresEndMillisSoDurationChangePlusNewEventIdCanRebind() {
        val before = calendarEvent(eventId = 10, startMillis = todayStart, endMillis = todayStart + 3_600_000L)
        val after = calendarEvent(eventId = 99, startMillis = todayStart, endMillis = todayStart + 7_200_000L)
        assertEquals(CalendarScope.originKey(before), CalendarScope.originKey(after))
        // 标题/开始/规则变了就不算同一个原件
        assertFalse(CalendarScope.originKey(before) == CalendarScope.originKey(before.copy(title = "别的")))
        assertFalse(CalendarScope.originKey(before) == CalendarScope.originKey(before.copy(startMillis = todayStart + 60_000)))
        assertFalse(CalendarScope.originKey(before) == CalendarScope.originKey(before.copy(rrule = "FREQ=DAILY")))
    }

    // ---------------- 复核返工：远端墓碑未落成本机删除时不得复活 ----------------

    @Test
    fun headTombstoneWithLiveEventNeverResurrects_ownerLocalAndMirror() {
        // 可编辑 ownerLocal 原件：head 已是墓碑、本机旧事件还在、未选冲突、没有 pendingRemote → 以前会误走 EMIT_UPDATE
        assertEquals(
            CalendarCapturePolicy.Action.SKIP_PENDING_DELETE,
            CalendarCapturePolicy.decide(
                localDeviceId = devA, isReadOnlyRecord = false, ownerDevice = devA,
                livePresent = true, headPresent = false, headConflict = false, pendingRemote = false,
                unchanged = false, headTombstone = true
            )
        )
        // 可编辑镜像（ownerDevice 仍是远端归属）：同样不得把旧镜像当本地新改动发版本/改 owner
        assertEquals(
            CalendarCapturePolicy.Action.SKIP_PENDING_DELETE,
            CalendarCapturePolicy.decide(
                localDeviceId = devB, isReadOnlyRecord = false, ownerDevice = devA,
                livePresent = true, headPresent = false, headConflict = false, pendingRemote = false,
                unchanged = false, headTombstone = true
            )
        )
        // 只读记录（归属端或非归属端）head 墓碑、旧事件还在 → 也不发版本
        assertEquals(
            CalendarCapturePolicy.Action.SKIP_PENDING_DELETE,
            CalendarCapturePolicy.decide(
                localDeviceId = devA, isReadOnlyRecord = true, ownerDevice = devA,
                livePresent = true, headPresent = false, headConflict = false, pendingRemote = false,
                unchanged = false, headTombstone = true
            )
        )
        // 删除落库后（livePresent=false）→ SKIP_UNCHANGED，不重复写墓碑
        assertEquals(
            CalendarCapturePolicy.Action.SKIP_UNCHANGED,
            CalendarCapturePolicy.decide(
                localDeviceId = devA, isReadOnlyRecord = false, ownerDevice = devA,
                livePresent = false, headPresent = false, headConflict = false, pendingRemote = false,
                unchanged = false, headTombstone = true
            )
        )
        // 对照：真正的新事件（没有任何版本：headPresent=false 且 headTombstone=false）才是 EMIT_UPDATE
        assertEquals(
            CalendarCapturePolicy.Action.EMIT_UPDATE,
            CalendarCapturePolicy.decide(
                localDeviceId = devA, isReadOnlyRecord = false, ownerDevice = devA,
                livePresent = true, headPresent = false, headConflict = false, pendingRemote = false,
                unchanged = false, headTombstone = false
            )
        )
        // 冲突仍然优先：冲突未选时不写（即使有墓碑 head 的可能）
        assertEquals(
            CalendarCapturePolicy.Action.SKIP_CONFLICT,
            CalendarCapturePolicy.decide(
                localDeviceId = devA, isReadOnlyRecord = false, ownerDevice = devA,
                livePresent = true, headPresent = false, headConflict = true, pendingRemote = false,
                unchanged = false, headTombstone = true
            )
        )
    }

    @Test
    fun tombstoneHeadRemovesPresentContentFromOutcomeSoEngineMustUseHeadFlag() {
        // 纯模型层：一个 local present 版本 + 覆盖它的远端墓碑 → outcome.content==null，且 heads[0].content.present==false。
        // 引擎里 head==null 不能当成「没有版本 / 新事件」，必须区分 tombstone（本次修复点）。
        val local = SyncVersion(id1, devA, 1, mapOf(devA to 1L), TodoContent(
            "原件", start, 30, null, "NONE", true, TodoContent.KIND_CALENDAR, false, "Room", null, null, false, devA
        ).normalized())
        val tomb = SyncVersion(id1, devB, 1, mapOf(devA to 1L, devB to 1L), Tombstone.of(local.content))
        val outcome = SyncLedger(listOf(local, tomb)).outcome(id1)
        assertFalse(outcome.conflict)
        assertNull(outcome.content)
        assertTrue(outcome.heads.isNotEmpty())
        assertFalse(outcome.heads[0].content.present)
    }
}
