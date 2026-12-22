package com.bellnote.parser

import com.bellnote.data.PARSED_DEFAULT_DURATION_MINUTES
import java.time.DayOfWeek
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.LocalTime
import java.time.ZoneId
import java.util.Locale

/**
 * 「一句话记一条」：本地把「明天下午三点交作业」这种话拆成标题 + 时间 + 时长。
 *
 * 刻意不调大模型：这句话几乎都是固定套路，本地规则又快又不要钱，也不怕断网。
 * 认不出时间就返回 null，调用方把原文当标题、让用户在编辑页点时间。
 */
object QuickParse {

    data class Result(
        val title: String,
        val startMillis: Long,
        val durationMinutes: Int
    )

    /**
     * 日期词 → 往后几天 + 剪掉之后留下的时段词。
     * 「明晚」不能整个剪掉：要留一个「晚上」，否则后面的十点会被当成上午十点。
     */
    private data class DayWord(val plusDays: Int, val period: String)

    private val DAY_WORDS = linkedMapOf(
        "大后天" to DayWord(3, ""),
        "后天" to DayWord(2, ""),
        "明天" to DayWord(1, ""),
        "明日" to DayWord(1, ""),
        "明早" to DayWord(1, "早上"),
        "明晚" to DayWord(1, "晚上"),
        "今天" to DayWord(0, ""),
        "今日" to DayWord(0, ""),
        "今晚" to DayWord(0, "晚上"),
        "今早" to DayWord(0, "早上")
    )

    private val WEEKDAY = Regex("(这|本|下)?(?:周|星期|礼拜)([一二三四五六日天])")
    private val MONTH_DAY = Regex("(?:(\\d{1,2})\\s*月\\s*)?(\\d{1,2})\\s*[日号]")
    private val DURATION = Regex("(\\d+(?:\\.\\d+)?)\\s*(?:个)?\\s*(小时|钟头)|(\\d{1,3})\\s*分钟")
    private val RELATIVE = Regex("(\\d{1,2}|半)\\s*(?:个)?\\s*(小时|钟头|分钟)\\s*(?:之?后|以后)")
    /** 一个时间点：前缀（可选）+ 小时 + 分隔符（: / 点 / 时）+ 分钟（可选，可为「半」）。 */
    private val TIME_TOKEN = Regex(
        "(上午|早上|早晨|凌晨|中午|下午|傍晚|晚上|夜里|晚)?\\s*(\\d{1,2})\\s*[:：点时]\\s*(半|\\d{1,2})?\\s*分?"
    )

    /**
     * 起止时间之间的「连接词 + 可选的结束日期词」：
     * 「到 / 至 / 待到 / 直到 / -」后面可以跟 周五 / 明天 / 12月25日 / 次日 等。
     * 连接词前面允许有标题文字（「去图书馆，待到周五」里的「去图书馆，」要留在标题里），
     * 所以这里只匹配 between 的结尾一段，不要求整段都是连接符。
     */
    private val RANGE_LINK = Regex(
        "(?:(?:一直|持续|再)?(?:待到|呆到|待至|呆至|等到|直到|到|至)|[~～\\-—－–])\\s*" +
            "(?:(?:(下|这|本)?(?:周|星期|礼拜)([一二三四五六日天])" +
            "|(\\d{1,2})\\s*月\\s*(\\d{1,2})\\s*[日号]?" +
            "|(大后天|后天|明天|明日|今天|今日|次日|翌日|第二天)))?\\s*(?:的)?\\s*$"
    )

    /**
     * 时间点前后紧贴的期限词：「十点之前交作业」「截止到十点」。
     * 这些词只是「什么时候」的补充说明，剪掉才对，不然标题会变成「之前交作业」。
     */
    private val DEADLINE_BEFORE = Regex("(?:截止|截至|最晚|限)\\s*(?:到|至)?\\s*$")
    private val DEADLINE_AFTER = Regex("^[\\s，,、]*(?:之前|以前|之内|以内|之后|以后|为止|前|后)")

    /** 中文数字（时间用，最大到 59）。 */
    private const val CN_NUMBER_CHARS = "零〇一二两三四五六七八九十"

    private val CN_DIGITS = mapOf(
        '零' to 0, '〇' to 0, '一' to 1, '二' to 2, '两' to 2, '三' to 3, '四' to 4,
        '五' to 5, '六' to 6, '七' to 7, '八' to 8, '九' to 9
    )
    private val WEEKDAY_MAP = mapOf(
        "一" to DayOfWeek.MONDAY, "二" to DayOfWeek.TUESDAY, "三" to DayOfWeek.WEDNESDAY,
        "四" to DayOfWeek.THURSDAY, "五" to DayOfWeek.FRIDAY, "六" to DayOfWeek.SATURDAY,
        "日" to DayOfWeek.SUNDAY, "天" to DayOfWeek.SUNDAY
    )

    /** 标题开头这些废话剪掉更好看。 */
    private val TITLE_NOISE = listOf("提醒我", "记得", "帮我", "给我", "我要", "需要", "安排")

    /** 微信群里那种「·通知：」「• 公告：」开头的列表符号，标题里不该带。 */
    private val LEADING_BULLET = Regex("^[\\s·•‧∙\\-—*]+")
    /** 「通知：」「群公告：」这种标签：后面跟冒号才剪，正文里的「通知大家」不动。 */
    private val LEADING_LABEL = Regex("^(?:群|系统|重要)?(?:通知|公告|提醒)\\s*[：:]\\s*")

    fun parse(
        input: String,
        now: Long = System.currentTimeMillis(),
        zone: ZoneId = ZoneId.systemDefault()
    ): Result? {
        val raw = input.trim()
        if (raw.isEmpty()) return null
        var rest = normalizeNumbers(raw)

        // 「2 小时后」这种相对说法：不需要日期。
        // 必须先于时长判断 —— 「2小时后」里的「2小时」不是时长。
        var duration = PARSED_DEFAULT_DURATION_MINUTES
        RELATIVE.find(rest)?.let { match ->
            val value = if (match.groupValues[1] == "半") 0.5 else match.groupValues[1].toDoubleOrNull() ?: 0.0
            val unit = match.groupValues[2]
            val minutes = if (unit.startsWith("小时") || unit == "钟头") (value * 60).toInt() else value.toInt()
            val title = cleanTitle(rest.removeRange(match.range), raw)
            return if (title == null) null else Result(title, now + minutes * 60_000L, duration)
        }

        DURATION.find(rest)?.let { match ->
            val hours = match.groupValues[1].toDoubleOrNull()
            val minutes = match.groupValues[3].toIntOrNull()
            duration = if (hours != null) (hours * 60).toInt() else (minutes ?: duration)
            duration = duration.coerceIn(5, 24 * 60)
            rest = rest.removeRange(match.range)
        }

        val nowDate = Instant.ofEpochMilli(now).atZone(zone)

        // 日期
        var date: LocalDate? = null
        var dateExplicit = false
        // 原文自己写了「今天 / 今日 / 今晚 / 今早」：就照原文留在今天，即使那个点已经过了。
        // （本人 2026-12-08 定：宁可日期忠实、待办落在过去，也不要悄悄挪到明天。）
        var todayExplicit = false
        WEEKDAY.find(rest)?.let { match ->
            val prefix = match.groupValues[1]
            val target = WEEKDAY_MAP[match.groupValues[2]] ?: DayOfWeek.MONDAY
            var candidate = nowDate.toLocalDate()
            while (candidate.dayOfWeek != target) candidate = candidate.plusDays(1)
            if (prefix == "下") candidate = candidate.plusWeeks(1)
            date = candidate
            dateExplicit = true
            rest = rest.removeRange(match.range)
        } ?: run {
            MONTH_DAY.find(rest)?.let { match ->
                val month = match.groupValues[1].toIntOrNull()
                val day = match.groupValues[2].toIntOrNull()
                if (day != null && day in 1..31) {
                    val m = (month ?: nowDate.monthValue).coerceIn(1, 12)
                    runCatching { LocalDate.of(nowDate.year, m, day) }.getOrNull()?.let {
                        date = it
                        dateExplicit = true
                        rest = rest.removeRange(match.range)
                    }
                }
            }
            if (date == null) {
                // 取原文里最先出现的那个日期词，而不是字典里排前面的那个：
                // 「今晚十点值班到明天早上六点」的起点是今晚，不能因为句尾有「明天」就先拿明天。
                val hit = DAY_WORDS.entries
                    .mapNotNull { (word, dayWord) ->
                        val at = rest.indexOf(word)
                        if (at >= 0) Triple(word, dayWord, at) else null
                    }
                    .sortedWith(compareBy<Triple<String, DayWord, Int>> { it.third }.thenByDescending { it.first.length })
                    .firstOrNull()
                if (hit != null) {
                    val (word, dayWord) = hit
                    date = nowDate.toLocalDate().plusDays(dayWord.plusDays.toLong())
                    dateExplicit = true
                    todayExplicit = dayWord.plusDays == 0
                    rest = rest.replaceFirst(
                        word,
                        if (dayWord.period.isEmpty()) " " else " ${dayWord.period} "
                    )
                }
            }
        }

        // 「11月14日 周六 化学课」：星期已经定了是哪天，把重复的日期词也剪掉，
        // 不然标题会变成「11月14日 化学课」
        if (date != null) {
            MONTH_DAY.find(rest)?.let { match -> rest = rest.removeRange(match.range) }
        }

        // 时间：先把所有时间点找出来，「起点 + 连接符 + 终点」就连成一段区间
        val times = TIME_TOKEN.findAll(rest).mapNotNull { match ->
            val rawHour = match.groupValues[2].toIntOrNull() ?: return@mapNotNull null
            val minute = minuteOf(match.groupValues[3])
            if (minute !in 0..59) return@mapNotNull null
            TimePoint(to24(match.groupValues[1], rawHour), minute, match)
        }.toList()
        if (times.isEmpty()) return null

        var startHour = times[0].hour
        var startMinute = times[0].minute
        var removeRanges = mutableListOf(times[0].match.range)
        val startBaseDate = date ?: nowDate.toLocalDate()
        for (i in 0 until times.size - 1) {
            val from = times[i]
            val to = times[i + 1]
            val betweenStart = from.match.range.last + 1
            val between = rest.substring(betweenStart, to.match.range.first)
            val link = RANGE_LINK.find(between) ?: continue
            // 「下午两点到四点半」：终点没写上午/下午，跟着起点的下午走；
            // 但「22:00 到 01:00」这种跨零点的，加 12 小时反而更早，就不加
            val samePeriod = to.hour < 12 && from.hour >= 12 &&
                (to.hour + 12) * 60 + to.minute > from.hour * 60 + from.minute
            val endHour = if (to.match.groupValues[1].isBlank() && samePeriod) to.hour + 12 else to.hour
            if (endHour !in 0..23) continue

            val startDateTime = LocalDateTime.of(startBaseDate, LocalTime.of(from.hour, from.minute))

            // 结束日期词。周X 相对开始那天往后找（「周四…待到周五」= 下一天）；
            // 明天/后天按原文相对今天，次日/第二天相对开始那天。
            var endDate: LocalDate? = null
            val weekdayPrefix = link.groupValues[1]
            val weekdayChar = link.groupValues[2]
            val month = link.groupValues[3].toIntOrNull()
            val day = link.groupValues[4].toIntOrNull()
            val dayWord = link.groupValues[5]
            if (weekdayChar.isNotEmpty()) {
                WEEKDAY_MAP[weekdayChar]?.let { target ->
                    var ahead = (target.value - startBaseDate.dayOfWeek.value + 7) % 7
                    if (weekdayPrefix == "下") ahead += 7
                    endDate = startBaseDate.plusDays(ahead.toLong())
                }
            } else if (month != null && day != null) {
                runCatching { LocalDate.of(startBaseDate.year, month, day) }.getOrNull()?.let { d ->
                    endDate = if (d.isBefore(startBaseDate)) d.plusYears(1) else d
                }
            } else if (dayWord.isNotEmpty()) {
                endDate = when (dayWord) {
                    "今天", "今日" -> nowDate.toLocalDate()
                    "明天", "明日" -> nowDate.toLocalDate().plusDays(1)
                    "后天" -> nowDate.toLocalDate().plusDays(2)
                    "大后天" -> nowDate.toLocalDate().plusDays(3)
                    "次日", "翌日", "第二天" -> startBaseDate.plusDays(1)
                    else -> null
                }
            }
            if (endDate == null) {
                // 没写结束日期：终点时刻比起点晚 → 同一天；否则就是跨了零点（如 22:00 到 01:00）
                val startClock = from.hour * 60 + from.minute
                val endClock = endHour * 60 + to.minute
                endDate = if (endClock > startClock) startBaseDate else startBaseDate.plusDays(1)
            }
            var endDateTime = LocalDateTime.of(endDate, LocalTime.of(endHour, to.minute))
            if (!endDateTime.isAfter(startDateTime)) {
                // 明写了日期词但结束不晚于开始：周X 顺到下一周、月日顺到明年；其余顺到次日
                endDateTime = when {
                    weekdayChar.isNotEmpty() -> endDateTime.plusWeeks(1)
                    month != null -> endDateTime.plusYears(1)
                    else -> endDateTime.plusDays(1)
                }
            }
            val span = java.time.Duration.between(startDateTime, endDateTime).toMinutes()
            if (span <= 0) continue
            duration = span.coerceIn(5, 24 * 60).toInt()
            startHour = from.hour
            startMinute = from.minute
            // 只剪掉两个时间点 + 中间的连接词/结束日期词，中间夹着的「去图书馆」要留在标题里
            removeRanges = mutableListOf(
                from.match.range,
                (betweenStart + link.range.first)..(betweenStart + link.range.last),
                to.match.range
            )
            break
        }
        val h = startHour
        if (h !in 0..23 || startMinute !in 0..59) return null
        removeRanges.sortedByDescending { it.first }.forEach { range ->
            rest = removeTimeWithDeadline(rest, range)
        }

        val baseDate = date ?: nowDate.toLocalDate()
        var start: LocalDateTime
        try {
            start = LocalDateTime.of(baseDate, LocalTime.of(h, startMinute))
        } catch (e: Exception) {
            return null
        }

        // 只说「三点」没说哪天：今天已过就顺延到明天。
        // 但原文写了「今天」就照原文留在今天 —— 本人 2026-12-08 定：日期要忠实。
        if (start.isBefore(nowDate.toLocalDateTime())) {
            start = when {
                todayExplicit -> start
                !dateExplicit -> start.plusDays(1)
                baseDate == nowDate.toLocalDate() -> start.plusDays(1)
                else -> start.plusYears(1)
            }
        }

        val title = cleanTitle(rest, raw) ?: return null
        return Result(
            title = title,
            startMillis = start.atZone(zone).toInstant().toEpochMilli(),
            durationMinutes = duration
        )
    }

    /**
     * 把时间里的中文数字换成阿拉伯数字，后面正则就只认数字。
     * 只动「点/时」前后那一段：标题里的「第三章」「一次」不会被改坏。
     */
    private fun normalizeNumbers(text: String): String {
        // 「二十三点」「十一点」「九点」：点/时前面的小时
        var out = Regex("[$CN_NUMBER_CHARS]{1,3}(?=\\s*[点时])").replace(text) { match ->
            cnToInt(match.value)?.toString() ?: match.value
        }
        // 「九点五十」「十一点二十五分」：点/时后面的分钟（后面可能直接跟「到」「-」或句末）
        out = Regex(
            "(?<=[点时])(\\s*)([$CN_NUMBER_CHARS]{1,3})" +
                "(?=\\s*(?:分|到|至|~|～|-|—|－|–|$|[，,。；;、]))"
        ).replace(out) { match ->
            val number = cnToInt(match.groupValues[2])?.toString() ?: match.groupValues[2]
            match.groupValues[1] + number
        }
        return out
    }

    /** 中文读数 → 数字：五、十、十五、二十五、五十、五十九。认不出返回 null。 */
    private fun cnToInt(raw: String): Int? {
        val text = raw.trim()
        if (text.isEmpty()) return null
        if (text.length == 1) {
            return if (text == "十") 10 else CN_DIGITS[text[0]]
        }
        val ten = text.indexOf('十')
        if (ten < 0) {
            // 「一二」这种逐位写法少见，按两位数拼
            var value = 0
            for (c in text) {
                val digit = CN_DIGITS[c] ?: return null
                value = value * 10 + digit
            }
            return value
        }
        val tens = if (ten == 0) 1 else CN_DIGITS[text.substring(0, ten)[0]] ?: return null
        val ones = if (ten == text.lastIndex) 0 else {
            if (text.substring(ten + 1).length != 1) 0 else CN_DIGITS[text.last()] ?: return null
        }
        return tens * 10 + ones
    }

    /** 「半」是 30 分，空着是 0 分。 */
    private fun minuteOf(raw: String): Int = when {
        raw == "半" -> 30
        raw.isNotEmpty() -> raw.toIntOrNull() ?: 0
        else -> 0
    }

    /** 一个识别出来的时间点。 */
    private data class TimePoint(val hour: Int, val minute: Int, val match: MatchResult)

    private fun to24(prefix: String, hour: Int): Int = when {
        prefix.isBlank() -> hour
        prefix == "中午" -> if (hour in 1..5) hour + 12 else 12
        prefix in setOf("下午", "傍晚", "晚上", "夜里", "晚") -> if (hour in 0..11) hour + 12 else hour
        prefix == "凌晨" -> if (hour == 12) 0 else hour
        else -> hour
    }

    /** 把时间点连同前后紧贴的期限词一起剪掉：「明晚十点之前交作业」→「交作业」。 */
    private fun removeTimeWithDeadline(text: String, range: IntRange): String {
        var from = range.first
        var to = range.last
        DEADLINE_BEFORE.find(text.substring(0, from))?.let { from = it.range.first }
        DEADLINE_AFTER.find(text.substring(to + 1))?.let { to += it.value.length }
        return text.removeRange(from..to)
    }

    private fun cleanTitle(rest: String, raw: String): String? {
        var text = rest
        // 「·通知：大家今天下午14：05到…」：剪掉列表符号和「通知：」标签，
        // 不然标题会以「·通知：」开头（微信群里转出来的消息几乎都带这个）。
        text = text.replaceFirst(LEADING_BULLET, "")
        text = text.replaceFirst(LEADING_LABEL, "")
        for (noise in TITLE_NOISE) {
            text = text.replace(noise, " ")
        }
        text = text
            .replace(Regex("\\s+"), " ")
            // 剪掉时间/日期后会留下空格：「大家 到风雨馆集合」→「大家到风雨馆集合」。
            // 只合并中文之间、以及中文标点前的空格，英文单词之间的空格不动。
            .replace(Regex("(?<=[\\u4e00-\\u9fff])\\s+(?=[\\u4e00-\\u9fff])"), "")
            .replace(Regex("\\s+(?=[，。、；：！？,.;:])"), "")
            .trim()
            .trim('，', ',', '。', '.', '、', '；', ';', '：', ':', ' ', '的')
        if (text.isBlank()) return null
        return text.take(40)
    }

    /** 给「分享文本」用：整段里可能有多行，取第一行能解析出时间的。 */
    fun parseFirstLine(
        input: String,
        now: Long = System.currentTimeMillis(),
        zone: ZoneId = ZoneId.systemDefault()
    ): Result? {
        for (line in input.lines()) {
            val trimmed = line.trim()
            if (trimmed.length < 2) continue
            parse(trimmed, now, zone)?.let { return it }
        }
        return null
    }
}
