package com.bellnote.data

/**
 * 从日历事件行读时长：重复事件（RRULE 非空）的时长在 DURATION（如 PT30M、P1D），
 * 非重复事件用 DTEND - DTSTART；都没有时用默认值。纯函数，方便单测。
 */
object EventDuration {
    fun fromFields(startMillis: Long, endMillis: Long, rrule: String?, rfcDuration: String?): Int {
        if (!rrule.isNullOrBlank()) {
            return parseRfc(rfcDuration)
        }
        if (endMillis > startMillis) {
            return ((endMillis - startMillis) / 60_000L).toInt().coerceAtLeast(1)
        }
        return DEFAULT_DURATION_MINUTES
    }

    /** 解析 "PT90M" / "PT1H30M" / "P1D" 这类时长；空/非法/非正 → 默认 5 分钟。 */
    fun parseRfc(rfc: String?): Int {
        if (rfc.isNullOrBlank()) return DEFAULT_DURATION_MINUTES
        val days = Regex("(\\d+)D").find(rfc)?.groupValues?.get(1)?.toIntOrNull() ?: 0
        val hours = Regex("(\\d+)H").find(rfc)?.groupValues?.get(1)?.toIntOrNull() ?: 0
        val mins = Regex("(\\d+)M").find(rfc)?.groupValues?.get(1)?.toIntOrNull() ?: 0
        val total = days * 24 * 60 + hours * 60 + mins
        return if (total <= 0) DEFAULT_DURATION_MINUTES else total
    }
}
