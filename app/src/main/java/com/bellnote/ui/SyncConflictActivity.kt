package com.bellnote.ui

import android.graphics.Typeface
import android.os.Bundle
import android.util.TypedValue
import android.view.MenuItem
import android.view.View
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import com.bellnote.R
import com.bellnote.data.RepeatRule
import com.bellnote.sync.CalendarText
import com.bellnote.sync.SyncEngine
import com.bellnote.sync.SyncOps
import com.bellnote.sync.SyncVersion
import com.bellnote.sync.TodoOutcome
import com.bellnote.util.ThemeManager
import com.bellnote.util.enableHomeUp
import com.bellnote.util.handleHomeUp
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 冲突处理：把同一件事的并发版本按「版本 A / 版本 B …」逐个列出来（整条内容，不合并字段）。
 * 用户选定之前什么都不改；选完才生成覆盖所有旧分支的新版本并写回账本 / 日历。
 */
class SyncConflictActivity : AppCompatActivity() {

    private lateinit var engine: SyncEngine

    override fun onCreate(savedInstanceState: Bundle?) {
        ThemeManager.apply(this)
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_sync_conflict)
        enableHomeUp()
        title = "处理同步冲突"
        engine = SyncEngine(this)
    }

    override fun onResume() {
        super.onResume()
        reload()
    }

    /** M4：读版本表 / 算冲突都在 SyncOps 后台线程，算完 post 回主线程渲染。 */
    private fun reload() {
        SyncOps.run {
            val conflicts: List<TodoOutcome> = try {
                engine.conflictOutcomes()
            } catch (e: Exception) {
                emptyList()
            }
            val canResolve = try {
                val st = engine.status()
                com.bellnote.sync.SyncAccessRules.canResolveConflict(st.role)
            } catch (e: Exception) {
                false
            }
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                render(conflicts, canResolve)
            }
        }
    }

    private fun render(conflicts: List<TodoOutcome>, canResolve: Boolean = true) {
        val list = findViewById<LinearLayout>(R.id.listConflicts)
        list.removeAllViews()
        findViewById<View>(R.id.tvNoConflicts).visibility =
            if (conflicts.isEmpty()) View.VISIBLE else View.GONE
        if (!canResolve && conflicts.isNotEmpty()) {
            list.addView(TextView(this).apply {
                text = "只有域主或管理者能处理冲突。成员看到的冲突会两份都保留、不悄悄丢；请让域主或管理者来选。"
                setTextColor(colorOf(R.attr.bnTextPrimary))
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
                setPadding(0, dp(12), 0, dp(8))
            })
        }
        val sorted = conflicts.sortedWith(compareBy({ earliestStart(it) }, { it.todoId }))
        for (outcome in sorted) {
            val head = TextView(this).apply {
                text = "同一条待办 / 日程 · ${outcome.heads.size} 个并发版本，请选一个"
                setTextColor(colorOf(R.attr.bnTextPrimary))
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
                setTypeface(typeface, Typeface.BOLD)
                setPadding(0, dp(18), 0, dp(2))
            }
            list.addView(head)

            val heads = outcome.heads.sortedWith(compareBy({ it.deviceId }, { it.seq }))
            heads.forEachIndexed { index, version ->
                val label = versionLabel(index)
                val card = layoutInflater.inflate(R.layout.item_sync_version, list, false)
                card.findViewById<TextView>(R.id.tvVersionLabel).text = label
                card.findViewById<TextView>(R.id.tvVersionBody).text = describe(version)
                val choose = card.findViewById<Button>(R.id.btnChooseVersion)
                if (canResolve) {
                    choose.text = "选「$label」"
                    choose.setOnClickListener { confirmChoose(outcome, version, label) }
                } else {
                    choose.isEnabled = false
                    choose.text = "成员不能处理冲突"
                }
                list.addView(card)
            }
        }
    }

    /** 冲突标签：前 26 个用 A–Z，之后用数字（不会在 26 个后变成非字母，小项返工）。 */
    private fun versionLabel(index: Int): String =
        if (index < 26) "版本 " + ('A' + index) else "版本 ${index + 1}"

    private fun confirmChoose(outcome: TodoOutcome, version: SyncVersion, label: String) {
        AlertDialog.Builder(this)
            .setTitle("选「$label」？")
            .setMessage("会按这个版本生成一个新版本、覆盖所有旧分支，并写回本机账本和日历。旧版本仍留在同步版本记录里。")
            .setPositiveButton("就选它") { _, _ ->
                SyncOps.run {
                    try {
                        val ok = engine.resolveConflict(outcome.todoId, version.key)
                        runOnUiThread {
                            if (isFinishing || isDestroyed) return@runOnUiThread
                            toast(if (ok) "已选用 $label，并写回账本和日历" else "这个冲突已经处理过了")
                            reload()
                        }
                    } catch (e: Exception) {
                        runOnUiThread {
                            if (!isFinishing && !isDestroyed) toast("选定失败：" + e.javaClass.simpleName)
                        }
                    }
                }
            }
            .setNegativeButton("取消", null)
            .show()
    }

    private fun describe(version: SyncVersion): String {
        val c = version.content
        if (!c.present) {
            return if (c.title.isNotBlank()) {
                "删除（原：${c.title}）" + if (c.isCalendar) "\n类型：系统日程" else ""
            } else "删除（这个版本表示删掉这条记录）"
        }
        val fmt = SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.CHINA)
        if (c.isCalendar) {
            val fmtDay = SimpleDateFormat("yyyy-MM-dd", Locale.CHINA).apply {
                timeZone = java.util.TimeZone.getTimeZone("UTC")
            }
            return buildString {
                append("类型：系统日程")
                if (c.readOnly) append(" · 只读副本（原日程含参会人；不回写原账号、不发邀请）")
                append('\n')
                append("标题：").append(c.title).append('\n')
                if (c.allDay) {
                    append("日期：").append(fmtDay.format(Date(c.startMillis))).append(" 全天\n")
                } else {
                    append("开始时间：").append(fmt.format(Date(c.startMillis))).append('\n')
                }
                append("时长：").append(durationLabel(c.durationMinutes)).append('\n')
                append("地点：").append(c.location?.takeIf { it.isNotBlank() } ?: "（无）").append('\n')
                append("备注：").append(c.note?.takeIf { it.isNotBlank() } ?: "（无）").append('\n')
                append("重复：").append(CalendarText.repeatLabel(c.rrule.orEmpty().ifBlank { null }))
            }
        }
        return buildString {
            append("标题：").append(c.title).append('\n')
            append("开始时间：").append(fmt.format(Date(c.startMillis))).append('\n')
            append("时长：").append(c.durationMinutes).append(" 分钟\n")
            append("备注：").append(c.note?.takeIf { it.isNotBlank() } ?: "（无）").append('\n')
            append("重复：").append(repeatLabel(c.repeat))
        }
    }

    private fun durationLabel(minutes: Int): String = when {
        minutes >= 1440 && minutes % 1440 == 0 -> "${minutes / 1440} 天"
        minutes >= 1440 -> "${minutes / 1440} 天 ${(minutes % 1440) / 60} 小时"
        minutes >= 60 -> if (minutes % 60 == 0) "${minutes / 60} 小时" else "${minutes / 60} 小时 ${minutes % 60} 分钟"
        else -> "$minutes 分钟"
    }

    private fun repeatLabel(raw: String): String =
        RepeatRule.values().firstOrNull { it.name == raw }?.label ?: RepeatRule.NONE.label

    private fun earliestStart(outcome: TodoOutcome): Long =
        outcome.heads.mapNotNull { it.content.takeIf { c -> c.present }?.startMillis }.minOrNull() ?: Long.MAX_VALUE

    private fun colorOf(attr: Int): Int {
        val value = TypedValue()
        return if (theme.resolveAttribute(attr, value, true)) value.data else android.graphics.Color.GRAY
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun toast(message: String) {
        Toast.makeText(this, message, Toast.LENGTH_LONG).show()
    }

    override fun onOptionsItemSelected(item: MenuItem): Boolean {
        if (handleHomeUp(item)) return true
        return super.onOptionsItemSelected(item)
    }
}
