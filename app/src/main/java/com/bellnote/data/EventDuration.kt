package com.bellnote.data

/**
 * 从日历事件行读时长：重复事件（RRULE 非空）的时长在 DURATION（如 PT30M、P1D），
 * 非重复事件用 DTEND - DTSTART；都没有时用默认值。纯函数，方便单测。
 */
object EventDuration {
    /**
     * 编辑页保存时决定最终时长（安卓与鸿蒙同一规则）。
     * 编辑已有日程且时长输入框文本与打开时预填的原始时长一致（没改过）→ 保留原始时长，
     * 多日全天（如 2880）不会被上限截断；改过时长或新建 → 仍按原规则夹在 5..1440。
     * [originalDurationMinutes] 为 null 表示新建（没有可保留的原值）。
     */
    fun resolveEditDuration(inputText: String, originalDurationMinutes: Int?): Int {
        val text = inputText.trim()
        if (originalDurationMinutes != null && originalDurationMinutes > 0 &&
            text == originalDurationMinutes.toString()
        ) {
            return originalDurationMinutes
        }
        val duration = text.toIntOrNull() ?: 60
        return duration.coerceIn(DEFAULT_DURATION_MINUTES, 24 * 60)
    }

    fun fromFields(startMillis: Long, endMillis: Long, rrule: String?, rfcDuration: String?): Int {
        // 重复事件优先读 DURATION；DURATION 缺失/解析不出/非正时，第三方事件常用 DTEND 记时长，回落 DTEND-DTSTART。
        if (!rrule.isNullOrBlank()) {
            parseRfcMinutesOrNull(rfcDuration)?.let { return it }
        }
        if (endMillis > startMillis) {
            return ((endMillis - startMillis) / 60_000L).toInt().coerceAtLeast(1)
        }
        return DEFAULT_DURATION_MINUTES
    }

    /** 解析 "PT90M" / "PT1H30M" / "P1D" / "P1W" / "PT30S" 这类时长；空/非法/非正 → 默认 5 分钟。 */
    fun parseRfc(rfc: String?): Int = parseRfcMinutesOrNull(rfc) ?: DEFAULT_DURATION_MINUTES

    /** 各时间单位累加为秒；不足 1 分钟按 1 分钟向上取整，空/非法/非正 → null。 */
    private fun parseRfcMinutesOrNull(rfc: String?): Int? {
        if (rfc.isNullOrBlank()) return null
        val text = rfc.uppercase()
        val weeks = Regex("(\\d+)W").find(text)?.groupValues?.get(1)?.toIntOrNull() ?: 0
        val days = Regex("(\\d+)D").find(text)?.groupValues?.get(1)?.toIntOrNull() ?: 0
        val hours = Regex("(\\d+)H").find(text)?.groupValues?.get(1)?.toIntOrNull() ?: 0
        val mins = Regex("(\\d+)M").find(text)?.groupValues?.get(1)?.toIntOrNull() ?: 0
        val secs = Regex("(\\d+)S").find(text)?.groupValues?.get(1)?.toIntOrNull() ?: 0
        val totalSeconds = weeks * 7L * 86_400L + days * 86_400L + hours * 3_600L + mins * 60L + secs
        if (totalSeconds <= 0) return null
        return ((totalSeconds + 59L) / 60L).toInt()
    }
}
