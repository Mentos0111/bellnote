package com.bellnote.ui

import android.Manifest
import android.app.DatePickerDialog
import android.app.TimePickerDialog
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.view.MenuItem
import android.view.View
import android.widget.ArrayAdapter
import android.widget.Button
import android.widget.EditText
import android.widget.Spinner
import android.widget.TextView
import android.widget.Toast
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import com.bellnote.util.ThemeManager
import com.bellnote.R
import com.bellnote.ai.LocalLlm
import com.bellnote.ai.TextEnginePlan
import com.bellnote.ai.TextExtractor
import com.bellnote.ai.VisionExtractor
import com.bellnote.data.CalendarRepository
import com.bellnote.data.DEFAULT_DURATION_MINUTES
import com.bellnote.data.MANUAL_DEFAULT_DURATION_MINUTES
import com.bellnote.data.RepeatRule
import com.bellnote.data.SOURCE_MANUAL
import com.bellnote.data.TodoItem
import com.bellnote.data.TodoSpec
import com.bellnote.data.TodoStore
import com.bellnote.data.Prefs
import com.bellnote.util.Permissions
import com.bellnote.util.enableHomeUp
import com.bellnote.util.handleHomeUp
import com.bellnote.util.TimeFormat
import java.util.Calendar

class EditActivity : AppCompatActivity() {

    private val repository by lazy { CalendarRepository(this) }

    private var eventId: Long = -1L
    private var eventCalendarId: Long = -1L
    private var startMillis: Long = 0L

    private lateinit var etTitle: EditText
    private lateinit var etDuration: EditText
    private lateinit var etNote: EditText
    private lateinit var spRepeat: Spinner
    private lateinit var tvWhen: TextView
    private lateinit var btnDelete: Button
    private lateinit var tvAiRetry: TextView

    private val requestCalendar = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { result ->
        if (result.values.all { it }) save()
        else toast("没有日历权限，写不进系统日历")
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        ThemeManager.apply(this)
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_edit)
        enableHomeUp()

        etTitle = findViewById(R.id.etTitle)
        etDuration = findViewById(R.id.etDuration)
        etNote = findViewById(R.id.etNote)
        spRepeat = findViewById(R.id.spRepeat)
        tvWhen = findViewById(R.id.tvWhen)
        btnDelete = findViewById(R.id.btnDelete)

        spRepeat.adapter = ArrayAdapter(
            this,
            android.R.layout.simple_spinner_item,
            RepeatRule.labels()
        ).also { it.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item) }

        eventId = intent.getLongExtra(EXTRA_EVENT_ID, -1L)
        startMillis = if (intent.hasExtra(EXTRA_TIME)) {
            intent.getLongExtra(EXTRA_TIME, defaultStart())
        } else {
            defaultStart()
        }

        if (eventId > 0) {
            title = getString(R.string.title_edit_old)
            btnDelete.visibility = View.VISIBLE
            etTitle.setText(intent.getStringExtra(EXTRA_TITLE).orEmpty())
            etNote.setText(intent.getStringExtra(EXTRA_NOTE).orEmpty())
            etDuration.setText(intent.getIntExtra(EXTRA_DURATION, DEFAULT_DURATION_MINUTES).toString())
            spRepeat.setSelection(RepeatRule.fromRaw(intent.getStringExtra(EXTRA_REPEAT)).ordinal)
            loadEvent(eventId)
        } else {
            title = getString(R.string.title_edit_new)
            etTitle.setText(intent.getStringExtra(EXTRA_TITLE).orEmpty())
            etNote.setText(intent.getStringExtra(EXTRA_NOTE).orEmpty())
            // 手动新建默认 1 小时；推送/截图识别那条路仍然走 5 分钟（DEFAULT_DURATION_MINUTES）
            etDuration.setText(
                intent.getIntExtra(EXTRA_DURATION, MANUAL_DEFAULT_DURATION_MINUTES).toString()
            )
            spRepeat.setSelection(RepeatRule.fromRaw(intent.getStringExtra(EXTRA_REPEAT)).ordinal)
        }
        updateWhenLabel()

        findViewById<Button>(R.id.btnDate).setOnClickListener { pickDate() }
        findViewById<Button>(R.id.btnTime).setOnClickListener { pickTime() }
        findViewById<Button>(R.id.btnSave).setOnClickListener { save() }
        btnDelete.setOnClickListener { confirmDelete() }

        // 「让 AI 再认一次」：设置里同时开了总开关和「文字识别用 AI」才出现
        tvAiRetry = findViewById(R.id.tvAiRetry)
        tvAiRetry.visibility =
            if (Prefs.aiAllowed(this) && Prefs.aiTextEnabled(this)) View.VISIBLE else View.GONE
        tvAiRetry.setOnClickListener { runAiRecognize() }
    }

    /**
     * 把标题框里的字交给云端 / 本地模型，认出几条就填回来。
     * 顺序由 [TextEnginePlan] 决定；两条路都没配好就提示去设置，不会白点一下。
     */
    private fun runAiRecognize() {
        val text = etTitle.text.toString().trim()
        if (text.isEmpty()) {
            toast("先写一句要记的事")
            return
        }
        val chain = TextEnginePlan.chain(
            cloudOn = Prefs.cloudModelEnabled(this),
            hasKey = Prefs.apiKey(this).isNotBlank(),
            localOn = Prefs.localModelEnabled(this),
            llmReady = LocalLlm.isReady(this)
        )
        if (chain.isEmpty()) {
            showAiNotReady()
            return
        }
        tvAiRetry.isEnabled = false
        tvAiRetry.text = "✦ 正在认…"
        val now = System.currentTimeMillis()
        Thread {
            val notes = mutableListOf<String>()
            var outcome: VisionExtractor.Outcome? = null
            for (engine in chain) {
                when (engine) {
                    TextEnginePlan.Engine.CLOUD -> {
                        val result = TextExtractor.extract(
                            apiKey = Prefs.apiKey(this),
                            model = Prefs.model(this),
                            text = text,
                            now = now,
                            baseUrl = Prefs.cloudBaseUrl(this)
                        )
                        if (result.specs.isNotEmpty()) {
                            outcome = result
                            break
                        }
                        notes += "云端：${result.error ?: "没有结果"}"
                    }

                    TextEnginePlan.Engine.LLM -> {
                        val result = LocalLlm.extract(this, text, now)
                        if (result.specs.isNotEmpty()) {
                            outcome = result
                            break
                        }
                        notes += "本地模型：${result.error ?: "没有结果"}"
                    }
                }
            }
            val specs = outcome?.specs.orEmpty()
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                tvAiRetry.isEnabled = true
                tvAiRetry.text = "✦ 让 AI 再认一次"
                if (specs.isEmpty()) {
                    toast(notes.firstOrNull()?.let { "没认出来：$it" } ?: "没认出来，先按本地规则填着")
                    return@runOnUiThread
                }
                val spec = specs.first()
                etTitle.setText(spec.title)
                startMillis = spec.startMillis
                etDuration.setText(spec.durationMinutes.toString())
                if (!spec.note.isNullOrBlank()) etNote.setText(spec.note)
                spRepeat.setSelection(spec.repeat.ordinal)
                updateWhenLabel()
                toast(
                    if (specs.size > 1) {
                        "AI 认出 ${specs.size} 条，先填了第一条；其余的在首页分开记"
                    } else {
                        "已用 AI 结果更新"
                    }
                )
            }
        }.start()
    }

    /** 两条 AI 路都没配置好时，说清缺什么，别让用户以为按钮坏了。 */
    private fun showAiNotReady() {
        val hasKey = Prefs.apiKey(this).isNotBlank()
        val llmReady = LocalLlm.isReady(this)
        val message = buildString {
            append("两条 AI 路都没准备好：\n\n")
            append("· 云端模型：")
            append(
                when {
                    !Prefs.cloudModelEnabled(this@EditActivity) -> "没开"
                    hasKey -> "已开"
                    else -> "开着，但还没填 API Key"
                }
            )
            append("\n· 本地模型：")
            append(
                when {
                    !Prefs.localModelEnabled(this@EditActivity) -> "没开"
                    llmReady -> "已就绪"
                    else -> "开着，但模型还没下载"
                }
            )
            append("\n\n去「设置 → 识别方式」里打开任意一条，或直接按本地规则记。")
        }
        AlertDialog.Builder(this)
            .setTitle("AI 还没准备好")
            .setMessage(message)
            .setPositiveButton("知道了", null)
            .show()
    }

    private fun loadEvent(id: Long) {
        Thread {
            val item = repository.loadEvent(id)
            runOnUiThread {
                if (item == null) {
                    toast("这条事件已不在日历里")
                    return@runOnUiThread
                }
                eventCalendarId = item.calendarId
                startMillis = item.startMillis
                etTitle.setText(item.title)
                etNote.setText(item.note.orEmpty())
                etDuration.setText(item.durationMinutes.toString())
                spRepeat.setSelection(item.repeat.ordinal)
                updateWhenLabel()
            }
        }.start()
    }

    private fun defaultStart(): Long {
        val calendar = Calendar.getInstance()
        calendar.add(Calendar.HOUR_OF_DAY, 1)
        calendar.set(Calendar.MINUTE, 0)
        calendar.set(Calendar.SECOND, 0)
        calendar.set(Calendar.MILLISECOND, 0)
        return calendar.timeInMillis
    }

    private fun updateWhenLabel() {
        tvWhen.text = TimeFormat.full(startMillis)
    }

    private fun pickDate() {
        val calendar = Calendar.getInstance().apply { timeInMillis = startMillis }
        theme.applyStyle(R.style.BellnotePickerAccent, true)
        val dialog = DatePickerDialog(
            this,
            { _, year, month, day ->
                val updated = Calendar.getInstance().apply { timeInMillis = startMillis }
                updated.set(Calendar.YEAR, year)
                updated.set(Calendar.MONTH, month)
                updated.set(Calendar.DAY_OF_MONTH, day)
                startMillis = updated.timeInMillis
                updateWhenLabel()
            },
            calendar.get(Calendar.YEAR),
            calendar.get(Calendar.MONTH),
            calendar.get(Calendar.DAY_OF_MONTH)
        )
        dialog.setOnDismissListener { theme.applyStyle(R.style.BellnotePickerAccentRestore, true) }
        dialog.show()
    }

    private fun pickTime() {
        val calendar = Calendar.getInstance().apply { timeInMillis = startMillis }
        theme.applyStyle(R.style.BellnotePickerAccent, true)
        val dialog = TimePickerDialog(
            this,
            { _, hour, minute ->
                val updated = Calendar.getInstance().apply { timeInMillis = startMillis }
                updated.set(Calendar.HOUR_OF_DAY, hour)
                updated.set(Calendar.MINUTE, minute)
                updated.set(Calendar.SECOND, 0)
                startMillis = updated.timeInMillis
                updateWhenLabel()
            },
            calendar.get(Calendar.HOUR_OF_DAY),
            calendar.get(Calendar.MINUTE),
            true
        )
        dialog.setOnDismissListener { theme.applyStyle(R.style.BellnotePickerAccentRestore, true) }
        dialog.show()
    }

    private fun save() {
        val titleText = etTitle.text.toString().trim()
        if (titleText.isEmpty()) {
            toast("标题不能为空")
            return
        }
        val duration = etDuration.text.toString().trim().toIntOrNull() ?: 60
        val spec = TodoSpec(
            title = titleText,
            startMillis = startMillis,
            durationMinutes = duration.coerceIn(DEFAULT_DURATION_MINUTES, 24 * 60),
            note = etNote.text.toString().trim().ifBlank { null },
            repeat = RepeatRule.fromIndex(spRepeat.selectedItemPosition)
        )

        if (!Permissions.hasCalendar(this)) {
            requestCalendar.launch(
                arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)
            )
            return
        }

        val targetCalendar = when {
            eventId > 0 && eventCalendarId > 0 -> eventCalendarId
            else -> repository.defaultCalendarId()
        }
        if (targetCalendar <= 0) {
            toast("没有可写入的日历，请先到设置里选一个")
            startActivity(Intent(this, SettingsActivity::class.java))
            return
        }

        Thread {
            val store = TodoStore(this)
            var ok = false
            var denied: String? = null
            com.bellnote.sync.SyncGate.withLock {
                // B1：改日历之前先在同一 SyncGate 下判定这次同步能不能写（冲突 / 无效数据 / 写表前预检）
                val content = com.bellnote.sync.SyncWriteGuard.contentOf(spec)
                val pre = if (eventId > 0) {
                    com.bellnote.sync.SyncWriteGuard.forEventUpsert(this, eventId, content)
                } else {
                    com.bellnote.sync.SyncWriteGuard.forNew(this, content)
                }
                if (pre != null) {
                    denied = pre
                    return@withLock
                }
                if (eventId > 0) {
                    ok = repository.updateEvent(eventId, spec, targetCalendar)
                    if (ok) {
                        try {
                            store.updateByEventId(eventId, spec)
                        } catch (e: com.bellnote.sync.SyncWriteRejectedException) {
                            // 预检之后极少见的写表失败：账本事务已回滚，如实报原因
                            denied = e.code
                            ok = false
                        }
                    }
                } else {
                    val newId = repository.insertEvent(spec, targetCalendar)
                    if (newId > 0) {
                        try {
                            store.record(spec, newId, SOURCE_MANUAL)
                            ok = true
                        } catch (e: com.bellnote.sync.SyncWriteRejectedException) {
                            // 版本写失败：把刚写的日历事件补偿删掉，别留孤儿
                            repository.deleteEvent(newId)
                            denied = e.code
                            ok = false
                        }
                    }
                }
            }
            runOnUiThread {
                val why = denied
                if (why != null) {
                    toast("没保存：" + com.bellnote.sync.SyncWriteGuard.describe(why))
                } else if (ok) {
                    toast(if (eventId > 0) "已更新" else "已写入日历，双提醒已设置")
                    finish()
                } else {
                    toast("写入失败：换个目标日历再试")
                }
            }
        }.start()
    }

    private fun confirmDelete() {
        AlertDialog.Builder(this)
            .setTitle("删除这条待办")
            .setMessage("日历里的这条事件和它的提醒会一起删除。")
            .setPositiveButton("删除") { _, _ ->
                val id = eventId
                if (id <= 0) return@setPositiveButton
                Thread {
                    var ok = false
                    var denied: String? = null
                    com.bellnote.sync.SyncGate.withLock {
                        // B1：删日历之前先预检（冲突 / 超长旧字段也能删：墓碑构造会清大字段）
                        val pre = com.bellnote.sync.SyncWriteGuard.forEventDelete(this, id)
                        if (pre != null) {
                            denied = pre
                            return@withLock
                        }
                        ok = repository.deleteEvent(id)
                        if (ok) {
                            try {
                                TodoStore(this).markDeletedByEventIds(listOf(id))
                            } catch (e: com.bellnote.sync.SyncWriteRejectedException) {
                                denied = e.code
                                ok = false
                            }
                        }
                    }
                    runOnUiThread {
                        val why = denied
                        toast(
                            when {
                                why != null -> "没删成：" + com.bellnote.sync.SyncWriteGuard.describe(why)
                                ok -> "已删除"
                                else -> "删除失败"
                            }
                        )
                        if (ok) finish()
                    }
                }.start()
            }
            .setNegativeButton("取消", null)
            .show()
    }

    private fun toast(message: String) {
        Toast.makeText(this, message, Toast.LENGTH_SHORT).show()
    }

    override fun onOptionsItemSelected(item: MenuItem): Boolean {
        if (handleHomeUp(item)) return true
        return super.onOptionsItemSelected(item)
    }

    companion object {
        const val EXTRA_EVENT_ID = "event_id"
        const val EXTRA_TITLE = "title"
        const val EXTRA_TIME = "time"
        const val EXTRA_DURATION = "duration"
        const val EXTRA_NOTE = "note"
        const val EXTRA_REPEAT = "repeat"

        fun intentForItem(context: Context, item: TodoItem): Intent =
            Intent(context, EditActivity::class.java).apply {
                putExtra(EXTRA_EVENT_ID, item.id)
                putExtra(EXTRA_TITLE, item.title)
                putExtra(EXTRA_TIME, item.startMillis)
                putExtra(EXTRA_DURATION, item.durationMinutes)
                putExtra(EXTRA_NOTE, item.note)
                putExtra(EXTRA_REPEAT, item.repeat.name)
            }

        fun intentForSpec(context: Context, spec: TodoSpec): Intent =
            Intent(context, EditActivity::class.java).apply {
                putExtra(EXTRA_TITLE, spec.title)
                putExtra(EXTRA_TIME, spec.startMillis)
                putExtra(EXTRA_DURATION, spec.durationMinutes)
                putExtra(EXTRA_NOTE, spec.note)
                putExtra(EXTRA_REPEAT, spec.repeat.name)
            }
    }
}
