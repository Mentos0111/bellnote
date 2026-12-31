package com.bellnote.data

/**
 * 同一条待办（标题 + 开始时间都相同）重新推过来时，内容是不是变了。
 *
 * 用在哪：ntfy 重发 / 补查重放 / 老师改了备注又发一遍。
 * 没变就别再动日历（避免重复写、避免把用户手改的地方刷掉）；
 * 变了就 updateEvent 覆盖 —— 以前是一律当重复跳过，导致「改了备注手机上还是旧的」。
 */
object SpecDiff {

    fun differs(item: TodoItem, spec: TodoSpec): Boolean {
        if (item.title.trim() != spec.title.trim()) return true
        if (item.durationMinutes != spec.durationMinutes) return true
        if (item.repeat != spec.repeat) return true
        if (item.allDay != spec.allDay) return true
        return normalize(item.note) != normalize(spec.note)
    }

    /**
     * 旧通知/文字识别命中已有项时，真正要写入的规格。
     * 解析器没有重复信息（NONE）而已有项是重复日程时，沿用已有重复规则，避免更新把重复清掉。
     * 已有项本来不重复、或解析结果显式给出重复时，保持原来的规则。
     */
    fun updateSpecForExisting(item: TodoItem, spec: TodoSpec): TodoSpec {
        // 解析器不知道重复（NONE）：命中已有重复日程时沿用已有规则，避免更新把它清掉。
        // 已有项本来不重复、或解析结果显式给出重复（非 NONE）时保持原逻辑。
        if (item.repeat != RepeatRule.NONE && spec.repeat == RepeatRule.NONE) {
            return spec.copy(repeat = item.repeat)
        }
        return spec
    }

    /** 命中已有项时是否真的需要更新：按真正要写入的规格比较。 */
    fun differsForExisting(item: TodoItem, spec: TodoSpec): Boolean =
        differs(item, updateSpecForExisting(item, spec))

    private fun normalize(note: String?): String =
        note.orEmpty().replace("\r\n", "\n").trim()
}
