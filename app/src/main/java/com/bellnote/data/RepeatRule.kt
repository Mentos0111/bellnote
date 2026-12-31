package com.bellnote.data

/** 重复规则，直接对应 RRULE 字符串。 */
enum class RepeatRule(val label: String, val rrule: String?) {
    NONE("不重复", null),
    DAILY("每天", "FREQ=DAILY"),
    WEEKLY("每周", "FREQ=WEEKLY"),
    MONTHLY("每月", "FREQ=MONTHLY"),
    YEARLY("每年", "FREQ=YEARLY");

    companion object {
        fun labels(): List<String> = values().map { it.label }

        fun fromLabel(label: String): RepeatRule =
            values().firstOrNull { it.label == label } ?: NONE

        fun fromIndex(index: Int): RepeatRule =
            values().getOrNull(index) ?: NONE

        /**
         * 更新已有事件时要写入的 RRULE 文本（纯决策，便于单测）。
         * [existingRawRrule] 是系统日历里该事件当前的 RRULE 原文。
         * - spec 不是不重复、且原 RRULE 解析出的频率与 spec 相同 → 返回原 RRULE 原文，
         *   保住外部 App 写的 BYDAY/INTERVAL/UNTIL 等细节；
         * - 频率变了、原来不重复、原 RRULE 读不到或解析不出、或改为不重复 → 返回 null 或标准频率规则，
         *   按 spec 写新值（null 由更新路径清空 RRULE/DURATION）。
         */
        fun rruleForUpdate(existingRawRrule: String?, spec: RepeatRule): String? {
            if (spec == NONE) return null
            val existing = existingRawRrule?.trim()
            if (!existing.isNullOrEmpty() && fromRaw(existing) == spec) return existing
            return spec.rrule
        }

        /** 兼容 none / daily / 每周 / 每天 / RRULE 原文等多种写法。 */
        fun fromRaw(raw: String?): RepeatRule {
            val r = raw?.trim()?.lowercase() ?: return NONE
            if (r.isEmpty()) return NONE
            // RRULE 原文：精确取 FREQ= 的值，兼容 FREQ 不在首位、带 BYDAY/INTERVAL/UNTIL；
            // 不让 BYDAY 里的 day 被下面的泛匹配误认成「每天」。
            val freq = Regex("(?:^|[;\\s:])freq\\s*=\\s*([a-z]+)").find(r)?.groupValues?.get(1)
            if (freq != null) {
                return when (freq) {
                    "daily" -> DAILY
                    "weekly" -> WEEKLY
                    "monthly" -> MONTHLY
                    "yearly" -> YEARLY
                    else -> NONE
                }
            }
            // 是 RRULE 片段却没写能识别的 FREQ：不猜成某个频率
            if (Regex("(?:^|[;\\s])(freq|byday|bymonthday|bymonth|byyearday|byweekno|bysetpos|interval|until|count|wkst)\\s*=").containsMatchIn(r)) {
                return NONE
            }
            return when {
                r in setOf("none", "no", "null", "不重复", "无", "单次", "一次", "once", "-") -> NONE
                r.contains("daily") || r.contains("day") || r.contains("每天") || r.contains("每日") || r == "d" -> DAILY
                r.contains("weekly") || r.contains("week") || r.contains("每周") || r.contains("每星期") || r.contains("周") -> WEEKLY
                r.contains("monthly") || r.contains("month") || r.contains("每月") || r.contains("月") -> MONTHLY
                r.contains("yearly") || r.contains("year") || r.contains("每年") || r.contains("年") -> YEARLY
                else -> NONE
            }
        }
    }
}
