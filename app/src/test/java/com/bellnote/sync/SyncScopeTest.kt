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
    fun calendarWritePolicyBlocksAllMirrorEditsAndAllowsWritableOwner() {
        // 镜像（同步日程里）任何本地改删都不产版本
        assertFalse(CalendarWritePolicy.mayEmitLocalVersion(false, false, true))
        assertFalse(CalendarWritePolicy.mayEmitLocalVersion(false, true, true))
        assertFalse(CalendarWritePolicy.mayEmitLocalVersion(false, false, false))
        // 本机原件：无参会人可双向
        assertTrue(CalendarWritePolicy.mayEmitLocalVersion(true, false, true))
        // 含参会人的原件：只有归属设备能产生（远程镜像一律不行）
        assertTrue(CalendarWritePolicy.mayEmitLocalVersion(true, true, true))
        assertFalse(CalendarWritePolicy.mayEmitLocalVersion(true, true, false))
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
}
