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
import android.widget.CheckBox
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
import com.bellnote.data.EventDuration
import com.bellnote.data.MANUAL_DEFAULT_DURATION_MINUTES
import com.bellnote.data.RepeatRule
import com.bellnote.data.SOURCE_MANUAL
import com.bellnote.data.TodoItem
import com.bellnote.data.TodoSpec
import com.bellnote.data.TodoStore
import com.bellnote.data.Prefs
import com.bellnote.sync.EventSyncPolicy
import com.bellnote.sync.SpaceDevice
import com.bellnote.sync.SyncEngine
import com.bellnote.sync.SyncLimits
import com.bellnote.sync.SyncOps
import com.bellnote.sync.SyncPrefs
import com.bellnote.sync.SyncRole
import com.bellnote.sync.SyncSpaceName
import com.bellnote.util.Permissions
import com.bellnote.util.enableHomeUp
import com.bellnote.util.handleHomeUp
import com.bellnote.util.TimeFormat
import java.util.Calendar

class EditActivity : AppCompatActivity() {

    private val repository by lazy { CalendarRepository(this) }

    private var eventId: Long = -1L
    private var eventCalendarId: Long = -1L
    /** 编辑已有全天事件时保留全天（界面没有全天开关，不能因保存把它改成定时）。 */
    private var editingAllDay: Boolean = false
    /** 打开编辑页时预填的原始时长（仅编辑已有日程）；用来判断用户是否改过时长输入框。 */
    private var originalDurationMinutes: Int? = null
    private var startMillis: Long = 0L

    private lateinit var etTitle: EditText
    private lateinit var etDuration: EditText
    private lateinit var etNote: EditText
    private lateinit var spRepeat: Spinner
    private lateinit var tvWhen: TextView
    private lateinit var btnDelete: Button
    private lateinit var tvAiRetry: TextView

    // ---- 每条事项的同步勾选（默认不勾；同步关/停用置灰；成员对别人的事项只读并锁定已勾选）----
    private lateinit var cbSync: CheckBox
    private lateinit var tvSyncTargets: TextView
    private lateinit var tvSyncHint: TextView
    private val syncEngine by lazy { SyncEngine(this) }
    private var syncFeatureOn = false
    private var syncRole: SyncRole = SyncRole.PENDING
    private var syncInfo: SyncEngine.EventPolicyInfo? = null
    private var syncDevices: List<SpaceDevice> = emptyList()
    private var syncMyDeviceName: String = ""
    private var syncPolicy: EventSyncPolicy = EventSyncPolicy.LOCAL_ONLY
    private var syncStateLoaded = false
    private var editorLocked = false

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
        // 已有日程：先把它自己的日历 id 带上（保存时遇到回读未完成/失败，也绝不能回落到默认/目标日历去改别本日历）。
        if (eventId > 0) {
            eventCalendarId = intent.getLongExtra(EXTRA_CALENDAR_ID, -1L)
            editingAllDay = intent.getBooleanExtra(EXTRA_ALL_DAY, false)
            originalDurationMinutes = intent.getIntExtra(EXTRA_DURATION, DEFAULT_DURATION_MINUTES)
        }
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

        cbSync = findViewById(R.id.cbSync)
        tvSyncTargets = findViewById(R.id.tvSyncTargets)
        tvSyncHint = findViewById(R.id.tvSyncHint)
        setupSyncCard()
        loadSyncState()
    }

    // ---------------- 每条事项的同步勾选 / 发给谁 ----------------

    private fun setupSyncCard() {
        cbSync.setOnCheckedChangeListener { _, checked ->
            if (!syncStateLoaded) return@setOnCheckedChangeListener
            if (!syncFeatureOn || editorLocked) return@setOnCheckedChangeListener
            val next = if (checked) {
                EventSyncPolicy(enabled = true, targets = syncPolicy.targets)
            } else {
                EventSyncPolicy.LOCAL_ONLY
            }
            applyPolicyChoice(next)
        }
        tvSyncTargets.setOnClickListener {
            if (!syncFeatureOn || editorLocked || !syncPolicy.enabled) {
                toast("先勾选「同步到其他设备」，再选发给谁")
                return@setOnClickListener
            }
            chooseTargets()
        }
    }

    /** 从后台读同步状态（是否开启、我的角色、这条事项的勾选/名单/创建者）。 */
    private fun loadSyncState() {
        val id = eventId
        SyncOps.run {
            val on = SyncPrefs.isEnabled(this@EditActivity)
            var role = SyncRole.PENDING
            var info: SyncEngine.EventPolicyInfo? = null
            if (on) {
                try {
                    syncEngine.ensureMigrated()
                    val st = syncEngine.status()
                    role = st.role
                    syncMyDeviceName = st.myDeviceName
                    syncDevices = st.devices.filter {
                        it.role != SyncRole.PENDING && it.deviceId != st.myDeviceId && it.deviceId !in st.leftDevices
                    }
                    if (id > 0) {
                        val todoId = syncEngine.eventSyncId(id)
                        if (todoId != null) info = syncEngine.eventPolicyInfo(todoId)
                    }
                } catch (e: Exception) {
                }
            }
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                syncFeatureOn = on
                syncRole = role
                syncInfo = info
                syncStateLoaded = true
                if (info != null) {
                    syncPolicy = EventSyncPolicy(enabled = info.enabled, targets = info.targets)
                } else if (id <= 0) {
                    syncPolicy = EventSyncPolicy.LOCAL_ONLY // 新建默认不勾
                }
                applySyncState()
            }
        }
    }

    private fun applySyncState() {
        // 同步关闭：勾选框显示但置灰，不能改
        if (!syncFeatureOn) {
            cbSync.isChecked = false
            cbSync.isEnabled = false
            tvSyncTargets.visibility = View.GONE
            tvSyncHint.text = "同步未开启（默认关闭）：勾选框不可用。可在「跨设备同步」里新建或加入空间。"
            return
        }
        if (syncRole == SyncRole.PENDING) {
            cbSync.isChecked = false
            cbSync.isEnabled = false
            tvSyncTargets.visibility = View.GONE
            tvSyncHint.text = "已加入空间，等域主分配角色后才能查看和编辑事项。"
            lockEditor()
            return
        }
        val info = syncInfo
        if (eventId > 0 && info == null) {
            // 老空间（旧范围「仅 Bellnote」）里的系统日历事项：这个空间不包含它，勾选框显示但置灰。
            cbSync.isChecked = false
            cbSync.isEnabled = false
            tvSyncTargets.visibility = View.GONE
            tvSyncHint.text = "这个老空间的范围不含系统日历事项，不能勾选；要同步它请先停用，再新建空间（新空间两类都支持逐条勾选）。"
            return
        }
        if (eventId > 0 && info != null) {
            // 成员看别人创建的事项：只读，勾选框锁定「已勾选」
            if (info.role == SyncRole.MEMBER && !info.isCreator) {
                cbSync.isChecked = info.enabled
                cbSync.isEnabled = false
                tvSyncTargets.visibility = View.GONE
                tvSyncHint.text = "别人创建的事项：只读（成员只能改自己创建的事项）。如需修改请联系域主或管理者。"
                lockEditor()
                return
            }
            if (!info.canManageTargets) {
                cbSync.isEnabled = false
                tvSyncTargets.visibility = View.GONE
                tvSyncHint.text = "只能查看这条事项的同步设置。"
                return
            }
        }
        cbSync.isEnabled = true
        cbSync.isChecked = syncPolicy.enabled
        refreshSyncTargetsText()
    }

    private fun refreshSyncTargetsText() {
        if (!syncPolicy.enabled) {
            tvSyncTargets.visibility = View.GONE
            tvSyncHint.text = "不勾 = 仅本机：这条事项不会进入任何同步包，也不发给别的设备。"
            return
        }
        tvSyncTargets.visibility = View.VISIBLE
        val info = syncInfo
        val label = if (syncPolicy.targets == null) {
            "全部设备（现在和以后加入并分配了角色的设备）"
        } else {
            val ids = syncPolicy.targets.orEmpty()
            if (ids.isEmpty()) {
                "仅自己这台设备（创建者的设备永远保留原件）"
            } else {
                val names = (info?.devices ?: syncDevices).filter { it.deviceId in ids }
                    .map { it.name.ifBlank { it.deviceId.take(6) } }
                if (names.isEmpty()) "指定设备" else "指定设备：" + names.joinToString("、")
            }
        }
        tvSyncTargets.text = "发给谁：$label（点这里改）"
        tvSyncHint.text = "创建者的设备永远在名单里、原件只留在自己设备；被移出名单的设备下次同步删副本。"
    }

    private fun chooseTargets() {
        // 注意：新建事项还没有 syncInfo（还没落库），但不能就此静默 return，否则点「发给谁」没反应。
        val info = syncInfo
        val options = arrayOf("全部设备", "指定设备…", "仅本机（等同不勾）")
        AlertDialog.Builder(this)
            .setTitle("发给谁")
            .setItems(options) { _, which ->
                when (which) {
                    0 -> applyPolicyChoice(EventSyncPolicy(enabled = true, targets = null))
                    1 -> chooseSpecificTargets(info)
                    else -> applyPolicyChoice(EventSyncPolicy.LOCAL_ONLY)
                }
            }
            .show()
    }

    private fun chooseSpecificTargets(info: SyncEngine.EventPolicyInfo?) {
        // 候选：已分配角色、未退出、且不是创建者的设备（创建者的设备永远在名单里，不用勾也不能踢出）
        val candidates = info?.devices ?: syncDevices
        if (candidates.isEmpty()) {
            toast("现在没有其他已分配角色的设备：只能发给全部设备或仅本机")
            return
        }
        val labels = candidates.map { d ->
            val dup = candidates.count { it.name == d.name } > 1
            d.name.ifBlank { "设备" } + (if (dup) "（${d.deviceId.take(4)}）" else "") + " · " + d.role.label
        }.toTypedArray()
        val current = syncPolicy.targets ?: candidates.map { it.deviceId }.toSet()
        val checked = BooleanArray(candidates.size) { candidates[it].deviceId in current }
        AlertDialog.Builder(this)
            .setTitle("指定发给哪些设备")
            .setMultiChoiceItems(labels, checked) { _, which, isChecked -> checked[which] = isChecked }
            .setPositiveButton("确定") { _, _ ->
                val selected = candidates.filterIndexed { i, _ -> checked[i] }.map { it.deviceId }.toSet()
                applyPolicyChoice(EventSyncPolicy(enabled = true, targets = selected))
            }
            .setNegativeButton("取消", null)
            .show()
    }

    /**
     * 同步中的事项，备注开头带上「来自<创建者设备显示名>的待办」一行。
     * 只写创建者自己的设备名；不带时间；已有这行就不重复加。
     */
    private fun attributedNote(rawNote: String?): String? {
        if (!syncPolicy.enabled) return rawNote
        val info = syncInfo
        if (eventId > 0 && info != null && !info.isCreator) return rawNote
        val name = syncMyDeviceName.trim().ifBlank { "本机" }
        val tag = "来自${name}的待办"
        // 先把旧的署名行去掉（设备改过名后不能越加越多），再在开头加当前这一行。
        var base = rawNote?.trim().orEmpty()
        val subjectLine = Regex("^来自[^\\n]{1,24}的待办(?:\\n|$)")
        while (true) {
            val m = subjectLine.find(base) ?: break
            base = base.substring(m.range.last + 1).trimStart()
        }
        val combined = if (base.isEmpty()) tag else tag + "\n" + base
        // 加不进去（备注本身就快到上限）就不加署名，绝不截断用户原文。
        return if (combined.length <= SyncLimits.MAX_NOTE_CHARS) combined else rawNote
    }

    /**
     * 生效一条同步设置。已有事项立即落到引擎（勾选/取消勾选/名单变更都会触发一次同步）；
     * 新建事项先记在内存里，保存成功拿到事项号后再写（默认不勾，不勾就不写任何同步版本）。
     */
    private fun applyPolicyChoice(next: EventSyncPolicy) {
        syncPolicy = next
        refreshSyncTargetsText()
        if (eventId <= 0) return // 新事项：保存时再生效
        val info = syncInfo ?: return
        val todoId = info.todoId
        SyncOps.run {
            try {
                syncEngine.setEventPolicy(todoId, next)
                val fresh = syncEngine.eventPolicyInfo(todoId)
                runOnUiThread {
                    if (isFinishing || isDestroyed) return@runOnUiThread
                    if (fresh != null) {
                        syncInfo = fresh
                        syncPolicy = EventSyncPolicy(enabled = fresh.enabled, targets = fresh.targets)
                    }
                    applySyncState()
                }
            } catch (e: com.bellnote.sync.SyncWriteRejectedException) {
                // B5：写版本失败时引擎已把文档回滚；界面必须退回未勾选，并用清楚的原因提示。
                runOnUiThread {
                    if (isFinishing || isDestroyed) return@runOnUiThread
                    toast("没改成：" + com.bellnote.sync.SyncWriteGuard.describe(e.code))
                    val infoNow = syncInfo
                    if (infoNow != null) syncPolicy = EventSyncPolicy(enabled = infoNow.enabled, targets = infoNow.targets)
                    applySyncState()
                }
            } catch (e: com.bellnote.sync.SyncFormatException) {
                runOnUiThread {
                    if (isFinishing || isDestroyed) return@runOnUiThread
                    toast("没改成：" + SyncEngine.userMessage(e.code))
                    // 回滚界面为当前真实状态
                    val infoNow = syncInfo
                    if (infoNow != null) syncPolicy = EventSyncPolicy(enabled = infoNow.enabled, targets = infoNow.targets)
                    applySyncState()
                }
            } catch (e: Exception) {
                runOnUiThread {
                    if (!isFinishing && !isDestroyed) {
                        toast("没改成：" + e.javaClass.simpleName)
                        val infoNow = syncInfo
                        if (infoNow != null) syncPolicy = EventSyncPolicy(enabled = infoNow.enabled, targets = infoNow.targets)
                        applySyncState()
                    }
                }
            }
        }
    }

    private fun lockEditor() {
        if (editorLocked) return
        editorLocked = true
        etTitle.isEnabled = false
        etNote.isEnabled = false
        etDuration.isEnabled = false
        spRepeat.isEnabled = false
        findViewById<Button>(R.id.btnDate).isEnabled = false
        findViewById<Button>(R.id.btnTime).isEnabled = false
        findViewById<Button>(R.id.btnSave).isEnabled = false
        btnDelete.isEnabled = false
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
                editingAllDay = item.allDay
                originalDurationMinutes = item.durationMinutes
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
        if (editorLocked) {
            toast("这条事项当前只读，不能修改")
            return
        }
        val titleText = etTitle.text.toString().trim()
        if (titleText.isEmpty()) {
            toast("标题不能为空")
            return
        }
        val duration = EventDuration.resolveEditDuration(etDuration.text.toString(), originalDurationMinutes)
        val spec = TodoSpec(
            title = titleText,
            startMillis = startMillis,
            durationMinutes = duration,
            note = attributedNote(etNote.text.toString().trim().ifBlank { null }),
            repeat = RepeatRule.fromIndex(spRepeat.selectedItemPosition),
            allDay = editingAllDay
        )

        if (!Permissions.hasCalendar(this)) {
            requestCalendar.launch(
                arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)
            )
            return
        }

        val targetCalendar = if (eventId > 0) {
            // 已有日程必须写回它自己所在的日历；还没读到/读不到时拒绝保存，绝不回落默认/目标日历换日历。
            if (eventCalendarId <= 0) {
                toast("这条日程还没读取完，稍等一下再保存")
                return
            }
            eventCalendarId
        } else {
            repository.defaultCalendarId()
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
            var syncWarn: String? = null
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
                            // 新事项默认不勾：只有用户在勾选框里勾了，才写同步设置并生成版本（不勾 = 仅本机）。
                            if (syncFeatureOn && syncPolicy.enabled) {
                                val todoId = store.activeByEventId(newId)?.syncId
                                if (todoId != null) {
                                    try {
                                        syncEngine.setEventPolicy(todoId, syncPolicy)
                                    } catch (e2: Exception) {
                                        // B5：事项本身已保存；同步勾选没写成时引擎已回滚成未勾选，这里如实提示。
                                        syncWarn = when (e2) {
                                            is com.bellnote.sync.SyncWriteRejectedException -> e2.code
                                            is com.bellnote.sync.SyncFormatException -> e2.code
                                            else -> "version-write-failed"
                                        }
                                    }
                                }
                            }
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
                    val warn = syncWarn
                    if (warn != null) {
                        toast("已保存；但同步勾选没生效：" + com.bellnote.sync.SyncWriteGuard.describe(warn))
                    } else {
                        toast(if (eventId > 0) "已更新" else "已写入日历，双提醒已设置")
                    }
                    finish()
                } else {
                    toast("写入失败：换个目标日历再试")
                }
            }
        }.start()
    }

    private fun confirmDelete() {
        if (editorLocked) {
            toast("这条事项当前只读，不能删除")
            return
        }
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
        const val EXTRA_CALENDAR_ID = "calendar_id"
        const val EXTRA_ALL_DAY = "all_day"

        fun intentForItem(context: Context, item: TodoItem): Intent =
            Intent(context, EditActivity::class.java).apply {
                putExtra(EXTRA_EVENT_ID, item.id)
                putExtra(EXTRA_TITLE, item.title)
                putExtra(EXTRA_TIME, item.startMillis)
                putExtra(EXTRA_DURATION, item.durationMinutes)
                putExtra(EXTRA_NOTE, item.note)
                putExtra(EXTRA_REPEAT, item.repeat.name)
                putExtra(EXTRA_CALENDAR_ID, item.calendarId)
                putExtra(EXTRA_ALL_DAY, item.allDay)
            }

        fun intentForSpec(context: Context, spec: TodoSpec): Intent =
            Intent(context, EditActivity::class.java).apply {
                putExtra(EXTRA_TITLE, spec.title)
                putExtra(EXTRA_TIME, spec.startMillis)
                putExtra(EXTRA_DURATION, spec.durationMinutes)
                putExtra(EXTRA_NOTE, spec.note)
                putExtra(EXTRA_REPEAT, spec.repeat.name)
                putExtra(EXTRA_ALL_DAY, spec.allDay)
            }
    }
}
