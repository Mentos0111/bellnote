package com.bellnote.ui

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.MenuItem
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.widget.Button
import android.widget.ImageView
import android.widget.ProgressBar
import android.widget.TextView
import android.widget.Toast
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.IntentCompat
import com.bellnote.util.ThemeManager
import com.bellnote.R
import com.bellnote.ai.EnginePlan
import com.bellnote.ai.LocalLlm
import com.bellnote.ai.OfflineOcr
import com.bellnote.ai.VisionExtractor
import com.bellnote.data.CalendarRepository
import com.bellnote.data.Prefs
import com.bellnote.data.SOURCE_SHOT
import com.bellnote.data.TodoSpec
import com.bellnote.data.TodoStore
import com.bellnote.parser.ScreenTextParser
import com.bellnote.util.ImageUtils
import com.bellnote.util.Permissions
import com.bellnote.util.enableHomeUp
import com.bellnote.util.handleHomeUp
import com.bellnote.util.TimeFormat

/** 选一张聊天截图 → 压缩 → DeepSeek VLM 识别 → 带结果跳到编辑页确认。 */
class ImportActivity : AppCompatActivity() {

    private var imageUri: Uri? = null
    private lateinit var ivPreview: ImageView
    private lateinit var tvStatus: TextView
    private lateinit var btnPick: Button
    private lateinit var btnRecognize: Button
    private lateinit var btnRestore: Button
    private lateinit var progress: ProgressBar

    private val ui = Handler(Looper.getMainLooper())
    private var ticker: Runnable? = null
    private var startedAt = 0L

    /** 上一次识别的模型原始输出（用来在进程被杀后恢复现场）。 */
    private var lastRaw = ""

    /** 上一次识别是云端还是本地：决定 [lastRaw] 按 JSON 解还是按 OCR 原文解。 */
    private var lastEngine = Prefs.ENGINE_CLOUD

    companion object {
        const val EXTRA_AUTO_RECOGNIZE = "auto_recognize"

        /** 聊天截图字小，1280 长边会把字压糊；2000 是识别质量与上传体积的折中。 */
        const val RECOGNIZE_MAX_SIDE = 2000
        const val RECOGNIZE_QUALITY = 85

        /** 识别结果保留 3 天，超过就当过期清掉。 */
        const val PENDING_MAX_AGE_MS = 3 * 24 * 3600_000L

        const val STATE_URI = "state_uri"
        const val STATE_RAW = "state_raw"
        const val STATE_ENGINE = "state_engine"

        /** 从「截图建待办」通知点进来：带图 + 自动开始识别。 */
        fun intentForScreenshot(context: android.content.Context, uri: Uri, auto: Boolean): Intent =
            Intent(context, ImportActivity::class.java).apply {
                action = Intent.ACTION_VIEW
                data = uri
                putExtra(EXTRA_AUTO_RECOGNIZE, auto)
                addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP
                )
            }
    }

    private val picker = registerForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri != null) {
            try {
                contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            } catch (e: Exception) {
                // 相册返回的是一次性授权，取不到持久化权限也能立刻读，忽略即可
            }
            // 换了新图，上次的结果就不再适用，别再让用户点到旧结果。
            resetPending()
            showImage(uri)
            // 选完图直接开始识别，省一次点击；没配 Key 时 recognize() 会自己提示并跳设置
            tvStatus.postDelayed({
                if (!isFinishing && !isDestroyed) recognize()
            }, 320)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        ThemeManager.apply(this)
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_import)
        enableHomeUp()
        title = getString(R.string.title_import)

        ivPreview = findViewById(R.id.ivPreview)
        tvStatus = findViewById(R.id.tvStatus)
        btnPick = findViewById(R.id.btnPick)
        btnRecognize = findViewById(R.id.btnRecognize)
        btnRestore = findViewById(R.id.btnRestore)
        progress = findViewById(R.id.progress)

        btnPick.setOnClickListener { picker.launch(arrayOf("image/*")) }
        btnRecognize.setOnClickListener { recognize() }
        btnRestore.setOnClickListener { restorePending() }

        handleIncomingIntent(intent)

        val savedRaw = savedInstanceState?.getString(STATE_RAW).orEmpty()
        val savedUri = savedInstanceState?.getString(STATE_URI)
        val savedEngine = savedInstanceState?.getString(STATE_ENGINE) ?: Prefs.ENGINE_CLOUD
        if (savedRaw.isNotBlank()) {
            offerRestore(savedRaw, savedUri, savedEngine)
        } else if (imageUri == null) {
            // 从相册/分享带着图进来的，就别再把上一次的旧结果顶上来
            offerRestoreFromPrefs()
        } else {
            maybeAutoRecognize(intent)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent)
        maybeAutoRecognize(intent)
    }

    /** 截图通知点进来时直接开识别，省掉一次「点识别」。 */
    private fun maybeAutoRecognize(intent: Intent?) {
        val auto = intent?.getBooleanExtra(EXTRA_AUTO_RECOGNIZE, false) ?: false
        if (!auto || imageUri == null) return
        tvStatus.postDelayed({
            if (!isFinishing && !isDestroyed && imageUri != null) recognize()
        }, 400)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        imageUri?.let { outState.putString(STATE_URI, it.toString()) }
        if (lastRaw.isNotBlank()) {
            outState.putString(STATE_RAW, lastRaw)
            outState.putString(STATE_ENGINE, lastEngine)
        }
    }

    override fun onDestroy() {
        stopWaiting()
        super.onDestroy()
    }

    private fun handleIncomingIntent(intent: Intent?) {
        val target = intent ?: return
        val uri = when (target.action) {
            Intent.ACTION_SEND -> IntentCompat.getParcelableExtra(
                target, Intent.EXTRA_STREAM, Uri::class.java
            )
            Intent.ACTION_VIEW -> target.data
            else -> null
        }
        if (uri != null) showImage(uri)
    }

    /** 清掉「上次结果」，换图或重新识别时调用。 */
    private fun resetPending() {
        lastRaw = ""
        if (::btnRestore.isInitialized) btnRestore.visibility = View.GONE
        Prefs.clearPendingImport(this)
    }

    private fun showImage(uri: Uri) {
        imageUri = uri
        try {
            val bitmap = ImageUtils.loadBitmap(this, uri, 1200)
            if (bitmap == null) {
                tvStatus.text = "这张图读不出来，换一张试试"
            } else {
                ivPreview.setImageBitmap(bitmap)
                tvStatus.text = "已选好截图，会自动开始识别；也可以点下面的按钮"
            }
        } catch (e: Exception) {
            tvStatus.text = "读图失败：${e.message}"
        }
    }

    /**
     * 识别入口：按「识别方式」算出一条优先级链，逐个试，拿到结果就停。
     *
     * 以前云端 / 本地模型 / 本地规则各写一套回退，改一处忘一处；现在顺序由 [EnginePlan] 决定，
     * 这里只负责「按顺序执行 + 把每一级的失败原因攒起来」。
     */
    private fun recognize() {
        val uri = imageUri
        if (uri == null) {
            toast("先选一张截图")
            return
        }
        val aiAllowed = Prefs.aiAllowed(this) && Prefs.aiImageEnabled(this)
        val chain = EnginePlan.chain(
            EnginePlan.Input(
                // 总开关关掉 = 一个模型都不许用；「截图识别用 AI」关掉 = 截图只用本机规则
                cloudOn = aiAllowed && Prefs.cloudModelEnabled(this),
                localOn = aiAllowed && Prefs.localModelEnabled(this),
                hasKey = Prefs.apiKey(this).isNotBlank(),
                online = isOnline(),
                llmReady = LocalLlm.isReady(this)
            )
        )
        if (chain.isEmpty()) {
            tvStatus.text = "没有可用的识别方式，去设置里选一个"
            return
        }
        btnRecognize.text = "识别这张图"
        btnRecognize.isEnabled = false
        btnPick.isEnabled = false
        btnRestore.visibility = View.GONE
        lastRaw = ""
        startWaiting()
        runChain(chain, 0, uri, mutableListOf())
    }

    /** 按顺序执行；每一级失败就把原因记下来，交给下一级。 */
    private fun runChain(
        chain: List<EnginePlan.Engine>,
        index: Int,
        uri: android.net.Uri,
        notes: MutableList<String>
    ) {
        if (isFinishing || isDestroyed) return
        if (index >= chain.size) {
            failChain(notes)
            return
        }
        val engine = chain[index]
        tvStatus.text = if (index == 0) {
            when (engine) {
                EnginePlan.Engine.CLOUD -> "云端识别中…"
                EnginePlan.Engine.LLM -> "本地模型识别中（第一次要加载几秒）…"
                EnginePlan.Engine.LOCAL -> "正在用本地 OCR 识别（不联网）…"
            }
        } else {
            "改用${engineLabel(engine)}再试…"
        }

        when (engine) {
            EnginePlan.Engine.CLOUD -> cloudStep(uri) { outcome, cost ->
                if (outcome.specs.isEmpty()) {
                    notes += "云端：${outcome.error ?: "没有结果"}"
                    runChain(chain, index + 1, uri, notes)
                } else {
                    handleOutcome(withHint(outcome, notes, "云端", cost), uri, Prefs.ENGINE_CLOUD)
                }
            }

            EnginePlan.Engine.LLM -> llmStep(uri) { _, outcome, cost ->
                if (outcome.specs.isEmpty()) {
                    notes += "本地模型：${outcome.error ?: "没有结果"}"
                    runChain(chain, index + 1, uri, notes)
                } else {
                    handleOutcome(withHint(outcome, notes, "本地模型", cost), uri, Prefs.ENGINE_CLOUD)
                }
            }

            EnginePlan.Engine.LOCAL -> localStep(uri) { text, cost ->
                val specs = ScreenTextParser.parse(text).ifEmpty {
                    ScreenTextParser.fallbackSpec(text)?.let { listOf(it) } ?: emptyList()
                }
                if (specs.isEmpty()) {
                    notes += "本地：没认出待办"
                    runChain(chain, index + 1, uri, notes)
                } else {
                    // 规则没认出时间、只是兜底出的时间，要在提示里说清
                    val guessed = ScreenTextParser.parse(text).isEmpty()
                    val extra = if (guessed) "本地没认出时间，先按明天 9:00 填，点进去改" else null
                    handleOutcome(
                        withHint(
                            VisionExtractor.Outcome(
                                spec = specs.firstOrNull(),
                                raw = text,
                                specs = specs
                            ),
                            notes,
                            "本地 OCR",
                            cost,
                            extra
                        ),
                        uri,
                        Prefs.ENGINE_LOCAL
                    )
                }
            }
        }
    }

    private fun failChain(notes: List<String>) {
        stopWaiting()
        btnRecognize.isEnabled = imageUri != null
        btnRecognize.text = "重试识别"
        btnPick.isEnabled = true
        tvStatus.text = "识别失败：\n" + notes.joinToString("\n").ifBlank { "没有可用的识别方式" }
    }

    private fun engineLabel(engine: EnginePlan.Engine): String = when (engine) {
        EnginePlan.Engine.CLOUD -> "云端"
        EnginePlan.Engine.LLM -> "本地模型"
        EnginePlan.Engine.LOCAL -> "本地识别"
    }

    /** 把「前几级为什么失败」和「这次用了谁、花了多久」拼进提示，界面和日志口径一致。 */
    private fun withHint(
        outcome: VisionExtractor.Outcome,
        notes: List<String>,
        label: String,
        costMs: Long,
        extra: String? = null
    ): VisionExtractor.Outcome {
        val text = buildString {
            if (notes.isNotEmpty()) append(notes.joinToString("；")).append('\n')
            if (extra != null) append(extra).append('\n')
            append("（$label，${costMs}ms）")
        }
        return outcome.copy(error = text.trim())
    }

    // ---------------- 三种引擎的单步执行（后台线程，回调回主线程） ----------------

    private fun cloudStep(uri: android.net.Uri, onDone: (VisionExtractor.Outcome, Long) -> Unit) {
        val apiKey = Prefs.apiKey(this)
        if (apiKey.isBlank()) {
            onDone(VisionExtractor.Outcome(null, "还没配置 DeepSeek API Key"), 0L)
            return
        }
        val model = Prefs.model(this)
        Thread {
            val base64 = ImageUtils.toJpegBase64(this, uri, RECOGNIZE_MAX_SIDE, RECOGNIZE_QUALITY)
            if (base64 == null) {
                ui.post {
                    if (!isFinishing && !isDestroyed) {
                        onDone(VisionExtractor.Outcome(null, "图片压缩失败"), 0L)
                    }
                }
                return@Thread
            }
            val kb = base64.length * 3 / 4 / 1024
            ui.post {
                if (!isFinishing && !isDestroyed) tvStatus.text = "已上传（约 $kb KB），等模型返回…"
            }
            val started = System.currentTimeMillis()
            val outcome = VisionExtractor.extract(apiKey, model, base64, baseUrl = Prefs.cloudBaseUrl(this))
            val cost = System.currentTimeMillis() - started
            ui.post { if (!isFinishing && !isDestroyed) onDone(outcome, cost) }
        }.start()
    }

    /** 先 OCR 再离线模型；任何一步失败都当这一级失败，交给下一级。 */
    private fun llmStep(
        uri: android.net.Uri,
        onDone: (String, VisionExtractor.Outcome, Long) -> Unit
    ) {
        if (!LocalLlm.isReady(this)) {
            onDone("", VisionExtractor.Outcome(null, "离线模型还没下载"), 0L)
            return
        }
        Thread {
            val bitmap = ImageUtils.loadBitmap(this, uri, 1600)
            if (bitmap == null) {
                ui.post {
                    if (!isFinishing && !isDestroyed) {
                        onDone("", VisionExtractor.Outcome(null, "图片读不出来"), 0L)
                    }
                }
                return@Thread
            }
            OfflineOcr.recognize(bitmap) { text ->
                if (text.startsWith("OCR 失败")) {
                    ui.post {
                        if (!isFinishing && !isDestroyed) {
                            onDone(text, VisionExtractor.Outcome(null, text), 0L)
                        }
                    }
                } else {
                    ui.post {
                        if (!isFinishing && !isDestroyed) {
                            tvStatus.text = "本地模型正在理解文字（第一次要十几秒）…"
                        }
                    }
                    Thread {
                        val started = System.currentTimeMillis()
                        val outcome = LocalLlm.extract(this, text, System.currentTimeMillis())
                        val cost = System.currentTimeMillis() - started
                        ui.post { if (!isFinishing && !isDestroyed) onDone(text, outcome, cost) }
                    }.start()
                }
            }
        }.start()
    }

    private fun localStep(uri: android.net.Uri, onDone: (String, Long) -> Unit) {
        Thread {
            val bitmap = ImageUtils.loadBitmap(this, uri, 1600)
            if (bitmap == null) {
                ui.post { if (!isFinishing && !isDestroyed) onDone("", 0L) }
                return@Thread
            }
            val started = System.currentTimeMillis()
            OfflineOcr.recognize(bitmap) { text ->
                val cost = System.currentTimeMillis() - started
                ui.post { if (!isFinishing && !isDestroyed) onDone(text, cost) }
            }
        }.start()
    }


    /** 有没有网（严格点：有网络且能上网，不然 auto 会在断网时白等二十秒）。 */
    private fun isOnline(): Boolean {
        return try {
            val cm = getSystemService(android.content.Context.CONNECTIVITY_SERVICE)
                as android.net.ConnectivityManager
            val net = cm.activeNetwork
            if (net == null) {
                false
            } else {
                val caps = cm.getNetworkCapabilities(net)
                caps != null &&
                    caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET)
            }
        } catch (e: Exception) {
            true
        }
    }

    private fun handleOutcome(
        outcome: VisionExtractor.Outcome,
        uri: Uri,
        engine: String = Prefs.ENGINE_CLOUD
    ) {
        stopWaiting()
        btnRecognize.isEnabled = true
        btnPick.isEnabled = true
        val specs = outcome.specs
        if (specs.isEmpty()) {
            tvStatus.text = "识别失败：${outcome.error}"
            btnRecognize.text = "重试识别"
            // 图还在，直接再点一次就行，不用重新选图
            btnRecognize.isEnabled = imageUri != null
            return
        }
        lastRaw = outcome.raw
        lastEngine = engine
        when (specs.size) {
            1 -> {
                // 单条走编辑页，编辑页自己带参数，不需要在设置里留现场
                val spec = specs.first()
                val extra = if (outcome.error.isNullOrBlank()) "" else "\n${outcome.error}"
                tvStatus.text =
                    "识别完成：${spec.title} / ${TimeFormat.full(spec.startMillis)}\n请在编辑页确认后再保存$extra"
                startActivity(EditActivity.intentForSpec(this, spec))
                // 识别页的活已经交给编辑页，关掉它，免得返回时还要多按一次
                finish()
            }
            else -> {
                // 多条要用户勾选，这一步最容易被来电/切后台打断，先把现场存下来
                if (outcome.raw.isNotBlank()) {
                    Prefs.savePendingImport(this, uri.toString(), outcome.raw, engine)
                }
                tvStatus.text = "识别完成：${specs.size} 条待办，勾选后写入"
                confirmBatch(specs)
            }
        }
    }

    // ---------------- 上次结果恢复 ----------------

    private fun offerRestoreFromPrefs() {
        val pending = Prefs.pendingImport(this) ?: return
        if (System.currentTimeMillis() - pending.at > PENDING_MAX_AGE_MS) {
            Prefs.clearPendingImport(this)
            return
        }
        offerRestore(pending.raw, pending.uri.ifBlank { null }, pending.engine)
    }

    /**
     * 把「上次的现场」读回成待办。
     *
     * 云端存的是模型输出的 JSON，本地存的是 OCR 原文——两者不能共用一套解析：
     * 以前一律按 JSON 解，本地识别的结果会被判成「已失效」，白丢一次。
     */
    private fun specsFromRaw(raw: String, engine: String): List<TodoSpec> = try {
        if (engine == Prefs.ENGINE_LOCAL) {
            ScreenTextParser.parse(raw).ifEmpty {
                ScreenTextParser.fallbackSpec(raw)?.let { listOf(it) } ?: emptyList()
            }
        } else {
            VisionExtractor.parseSpecs(VisionExtractor.stripFences(raw), System.currentTimeMillis())
        }
    } catch (e: Exception) {
        emptyList()
    }

    private fun offerRestore(raw: String, uriText: String?, engine: String = Prefs.ENGINE_CLOUD) {
        val specs = specsFromRaw(raw, engine)
        if (specs.isEmpty()) {
            Prefs.clearPendingImport(this)
            return
        }
        lastRaw = raw
        lastEngine = engine
        if (uriText != null && imageUri == null) {
            try {
                showImage(Uri.parse(uriText))
            } catch (e: Exception) {
                // 原图权限可能已经失效，恢复结果本身不受影响
            }
        }
        btnRestore.visibility = View.VISIBLE
        btnRestore.text = getString(R.string.btn_restore_last) + "（${specs.size} 条）"
        tvStatus.text = "上次识别到 ${specs.size} 条待办还没写入，可点上面按钮继续"
    }

    private fun restorePending() {
        val pending = Prefs.pendingImport(this)
        val raw = lastRaw.ifBlank { pending?.raw.orEmpty() }
        val engine = if (lastRaw.isBlank()) pending?.engine ?: lastEngine else lastEngine
        val specs = specsFromRaw(raw, engine)
        if (specs.isEmpty()) {
            toast("上次结果已经失效，重新识别一次吧")
            btnRestore.visibility = View.GONE
            Prefs.clearPendingImport(this)
            return
        }
        btnRestore.visibility = View.GONE
        when (specs.size) {
            1 -> {
                startActivity(EditActivity.intentForSpec(this, specs.first()))
                finish()
            }
            else -> {
                tvStatus.text = "恢复：${specs.size} 条待办，勾选后写入"
                confirmBatch(specs)
            }
        }
    }

    // ---------------- 批量写入 ----------------

    /**
     * 一张截图识别出多条时，逐条勾选要写哪些。
     * 勾选前先跟日历里已有的比一遍：同标题同时间的标成「已存在」并默认不勾 ——
     * 同一张截图重复识别时，最容易把待办写成两份。
     */
    private fun confirmBatch(specs: List<TodoSpec>) {
        tvStatus.text = "正在核对是否重复…"
        Thread {
            val repo = CalendarRepository(this)
            val duplicate = BooleanArray(specs.size)
            for (i in specs.indices) {
                duplicate[i] = try {
                    repo.findOwnEvents(specs[i].title, specs[i].startMillis).isNotEmpty()
                } catch (e: Exception) {
                    false
                }
            }
            ui.post {
                if (isFinishing || isDestroyed) return@post
                showBatchDialog(specs, duplicate)
            }
        }.start()
    }

    private fun showBatchDialog(specs: List<TodoSpec>, duplicate: BooleanArray) {
        if (duplicate.all { it }) {
            tvStatus.text = "这几条日历里都有了，没有重复写入"
            toast("这几条日历里都有了")
            return
        }
        val labels = specs.mapIndexed { index, spec ->
            val suffix = if (duplicate[index]) "（已在日历里）" else ""
            "${spec.title}｜${TimeFormat.monthDay(spec.startMillis)} · ${spec.durationMinutes} 分钟$suffix"
        }.toTypedArray()
        val checked = BooleanArray(specs.size) { !duplicate[it] }
        AlertDialog.Builder(this)
            .setTitle("识别到 ${specs.size} 条待办")
            .setMultiChoiceItems(labels, checked) { _, which, isChecked -> checked[which] = isChecked }
            .setPositiveButton("写入选中") { _, _ ->
                val picked = specs.filterIndexed { index, _ -> checked[index] }
                if (picked.isEmpty()) {
                    toast("一条都没选，没有写入")
                } else {
                    saveAll(picked)
                }
            }
            .setNeutralButton("只看第一条") { _, _ ->
                startActivity(EditActivity.intentForSpec(this, specs.first()))
                finish()
            }
            .setNegativeButton("取消", null)
            .show()
    }

    private fun saveAll(specs: List<TodoSpec>) {
        if (!Permissions.hasCalendar(this)) {
            toast("先给日历权限才能写入")
            return
        }
        tvStatus.text = "正在写入 ${specs.size} 条…"
        Thread {
            val repository = CalendarRepository(this)
            val store = TodoStore(this)
            val calendarId = repository.defaultCalendarId()
            if (calendarId <= 0) {
                ui.post {
                    if (isFinishing || isDestroyed) return@post
                    toast("没有可写入的日历，先去设置里选一个")
                }
                return@Thread
            }
            var done = 0
            var blockedCount = 0
            val reasons = LinkedHashSet<String>()
            for (spec in specs) {
                var denied: String? = null
                com.bellnote.sync.SyncGate.withLock {
                    // B1：插日历之前先在同一个 SyncGate 下预检（冲突 / 无效数据）
                    val content = com.bellnote.sync.SyncWriteGuard.contentOf(spec)
                    val pre = com.bellnote.sync.SyncWriteGuard.forNew(this, content)
                    if (pre != null) {
                        denied = pre
                        return@withLock
                    }
                    val eventId = repository.insertEvent(spec, calendarId)
                    if (eventId > 0) {
                        try {
                            store.record(spec, eventId, SOURCE_SHOT)
                            done++
                        } catch (e: com.bellnote.sync.SyncWriteRejectedException) {
                            // 账本事务已回滚：把刚写的日历事件补偿删掉，明确告诉用户没有保存
                            repository.deleteEvent(eventId)
                            denied = e.code
                        }
                    }
                }
                val code = denied
                if (code != null) {
                    blockedCount++
                    reasons.add(code)
                }
            }
            val saved = done
            val blocked = blockedCount
            val reasonText = reasons.joinToString("；") { com.bellnote.sync.SyncWriteGuard.describe(it) }
            ui.post {
                if (isFinishing || isDestroyed) return@post
                if (saved > 0) Prefs.clearPendingImport(this@ImportActivity)
                toast(
                    if (blocked > 0) "已写入 $saved / ${specs.size} 条（$blocked 条没保存：$reasonText）"
                    else "已写入 $saved / ${specs.size} 条"
                )
                tvStatus.text = if (blocked > 0) {
                    "已写入 $saved 条；$blocked 条没保存（$reasonText）"
                } else {
                    "已写入 $saved 条，可在主页查看、点开修改或长按删除"
                }
            }
        }.start()
    }

    // ---------------- 等待进度 ----------------

    private fun startWaiting() {
        startedAt = SystemClock.elapsedRealtime()
        progress.visibility = View.VISIBLE
        tvStatus.text = "正在压缩图片…"
        val runner = object : Runnable {
            override fun run() {
                val seconds = (SystemClock.elapsedRealtime() - startedAt) / 1000
                tvStatus.text = "识别中…已等 $seconds 秒（图越复杂越慢，最长约 2 分钟）"
                ui.postDelayed(this, 1000)
            }
        }
        ticker = runner
        ui.postDelayed(runner, 1500)
    }

    private fun stopWaiting() {
        ticker?.let { ui.removeCallbacks(it) }
        ticker = null
        if (::progress.isInitialized) progress.visibility = View.GONE
    }

    override fun onOptionsItemSelected(item: MenuItem): Boolean {
        if (handleHomeUp(item)) return true
        return super.onOptionsItemSelected(item)
    }

    private fun toast(message: String) {
        Toast.makeText(this, message, Toast.LENGTH_SHORT).show()
    }
}
