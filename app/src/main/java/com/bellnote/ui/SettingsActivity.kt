package com.bellnote.ui

import android.Manifest
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.view.View
import android.view.MenuItem
import android.widget.AdapterView
import android.widget.ArrayAdapter
import android.widget.Button
import android.widget.CheckBox
import android.widget.EditText
import android.widget.ImageView
import android.widget.Spinner
import android.widget.TextView
import android.widget.Toast
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AppCompatActivity
import com.bellnote.ai.LocalLlm
import com.bellnote.ai.LocalModels
import com.bellnote.util.SidebarEntry
import com.bellnote.util.ThemeManager
import com.bellnote.BuildConfig
import com.bellnote.R
import com.bellnote.data.CalendarRepository
import com.bellnote.data.Prefs
import com.bellnote.data.TodoStore
import com.bellnote.service.ReconcileScheduler
import com.bellnote.service.ScreenshotWatcher
import com.bellnote.util.CrashLog
import com.bellnote.util.DeviceVendor
import com.bellnote.util.IcsExport
import com.bellnote.util.LedgerBackup
import com.bellnote.util.Permissions
import com.bellnote.util.TimeFormat
import com.bellnote.util.enableHomeUp
import com.bellnote.util.handleHomeUp
import com.bellnote.util.SystemPages

class SettingsActivity : AppCompatActivity() {

    private val repository by lazy { CalendarRepository(this) }
    private var calendars: List<CalendarRepository.CalendarInfo> = emptyList()

    private lateinit var spCalendar: Spinner
    private lateinit var tvCalendarHint: TextView
    private lateinit var etRemind: EditText
    private lateinit var cbReconcile: CheckBox
    private lateinit var cbReconcileNotify: CheckBox
    private lateinit var spReconcileInterval: Spinner
    private lateinit var cbShotWatch: CheckBox
    private lateinit var cbDayProgress: CheckBox
    private lateinit var btnMediaPerm: Button
    private var intervalValues: List<Int> = emptyList()

    /** 导出内容先放这儿，用户选完文件再写（SAF 回调是异步的）。 */
    private var pendingExport: String? = null

    private val createIcs = registerForActivityResult(
        ActivityResultContracts.CreateDocument("text/calendar")
    ) { uri -> writeExport(uri) }

    private val createJson = registerForActivityResult(
        ActivityResultContracts.CreateDocument("application/json")
    ) { uri -> writeExport(uri) }

    private val requestCalendar = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { loadCalendars() }

    private val requestMedia = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) {
            ScreenshotWatcher.ensureStarted(this)
            toast(getString(R.string.shot_saved))
        } else {
            toast(getString(R.string.shot_watch_hint))
        }
    }

    private val requestNotifications = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        toast(if (granted) "通知已开启" else "没开通知：写日历结果、对账差异都不会弹提醒，App 里照样能看到")
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        ThemeManager.apply(this)
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_settings)
        enableHomeUp()
        title = getString(R.string.title_settings)

        spCalendar = findViewById(R.id.spCalendar)
        tvCalendarHint = findViewById(R.id.tvCalendarHint)
        etRemind = findViewById(R.id.etRemind)
        cbReconcile = findViewById(R.id.cbReconcile)
        cbReconcileNotify = findViewById(R.id.cbReconcileNotify)
        spReconcileInterval = findViewById(R.id.spReconcileInterval)
        cbShotWatch = findViewById(R.id.cbShotWatch)
        cbDayProgress = findViewById(R.id.cbDayProgress)
        btnMediaPerm = findViewById(R.id.btnMediaPerm)
        setupThemeSpinner()
        setupThemeModeSpinner()
        setupEndedStyleSpinner()
        setupEngineCards()
        setupAiSwitches()

        etRemind.setText(Prefs.remindMinutes(this).ifEmpty { listOf(1440, 60) }.joinToString(","))
        cbReconcile.isChecked = Prefs.reconcileEnabled(this)
        cbReconcileNotify.isChecked = Prefs.reconcileNotify(this)
        cbShotWatch.isChecked = Prefs.shotWatchEnabled(this)
        cbDayProgress.isChecked = Prefs.showDayProgress(this)
        btnMediaPerm.setOnClickListener { requestMediaPermission() }
        findViewById<Button>(R.id.btnNtfy).setOnClickListener {
            startActivity(Intent(this, ThirdPartyActivity::class.java))
        }
        findViewById<Button>(R.id.btnExportIcs).setOnClickListener { exportIcs() }
        findViewById<Button>(R.id.btnBackupLedger).setOnClickListener { backupLedger() }
        findViewById<Button>(R.id.btnGenerateConfigCode).setOnClickListener {
            startActivity(ConfigCodeActivity.intentFor(this, ConfigCodeActivity.MODE_GENERATE))
        }
        findViewById<Button>(R.id.btnImportConfigCode).setOnClickListener {
            startActivity(ConfigCodeActivity.intentFor(this, ConfigCodeActivity.MODE_IMPORT))
        }
        findViewById<Button>(R.id.btnOpenSync).setOnClickListener {
            startActivity(Intent(this, SyncActivity::class.java))
        }
        findViewById<Button>(R.id.btnCrashLog).setOnClickListener { showCrashLog() }
        findViewById<Button>(R.id.btnFeedback).setOnClickListener {
            startActivity(Intent(this, FeedbackActivity::class.java))
        }

        // 按需详细日志：默认关，打开前二次确认，关闭即删
        val cbVerbose = findViewById<android.widget.CheckBox>(R.id.cbVerboseLog)
        val tvVerbose = findViewById<TextView>(R.id.tvVerboseHint)
        fun renderVerbose() {
            val on = com.bellnote.util.VerboseLog.isEnabled(this)
            cbVerbose.isChecked = on
            tvVerbose.text = if (on) {
                val mins = com.bellnote.util.VerboseLog.remainingMs(this) / 60000
                "正在记录，约 ${mins} 分钟后自动清除；关掉开关会立刻删除。"
            } else {
                "默认关闭。打开后会记录消息标题、正文和请求 URL，只存本机应用私有目录，24 小时后自动清除；关掉开关立即删除。"
            }
        }
        renderVerbose()
        cbVerbose.setOnCheckedChangeListener { _, checked ->
            if (checked) {
                cbVerbose.isChecked = false
                androidx.appcompat.app.AlertDialog.Builder(this)
                    .setTitle("打开详细日志？")
                    .setMessage(
                        "会记录最近 24 小时的消息标题、正文和请求 URL，只写在本机应用私有目录，24 小时后自动清除。\n\n" +
                            "打包诊断时默认仍然不含它，需要你另外勾选。"
                    )
                    .setPositiveButton("打开") { _, _ ->
                        com.bellnote.util.VerboseLog.enable(this)
                        renderVerbose()
                    }
                    .setNegativeButton("取消", null)
                    .show()
            } else {
                com.bellnote.util.VerboseLog.disable(this)
                renderVerbose()
            }
        }

        // 离线大模型：下载 / 取消 / 试跑，按钮在「识别方式」选中本地模型时出现
        findViewById<Button>(R.id.btnPrivacy).setOnClickListener {
            com.bellnote.util.PrivacyGate.openFullText(this)
        }
        findViewById<Button>(R.id.btnOnboarding).setOnClickListener {
            startActivity(Intent(this, OnboardingActivity::class.java))
        }
        findViewById<Button>(R.id.btnHealth).setOnClickListener {
            startActivity(Intent(this, HealthActivity::class.java))
        }
        findViewById<Button>(R.id.btnAbout).setOnClickListener {
            startActivity(Intent(this, AboutActivity::class.java))
        }
        // 版本信息：手动检查更新。自动检查在每次冷启动时由 UpdateCenter 做。
        findViewById<TextView>(R.id.tvVersionHint).text =
            getString(R.string.version_check_hint, com.bellnote.net.UpdateChecker.currentVersionName(this))
        findViewById<Button>(R.id.btnCheckUpdate).setOnClickListener {
            UpdateCenter.manualCheck(this) { message ->
                if (message.isNotBlank()) toast(message)
            }
        }
        // 只给测试包：编译期注入了模拟更新地址才露出入口，普通构建保持 gone。
        val simulateUpdateUrl = BuildConfig.SIMULATE_UPDATE_URL
        if (simulateUpdateUrl.isNotBlank()) {
            findViewById<Button>(R.id.btnSimulateUpdate).apply {
                visibility = View.VISIBLE
                setOnClickListener { UpdateCenter.simulateNewVersion(this@SettingsActivity, simulateUpdateUrl) }
            }
        }
        renderNtfyEntry()
        setupIntervalSpinner()

        findViewById<Button>(R.id.btnReconcileNow).setOnClickListener {
            startActivity(Intent(this, ReconcileActivity::class.java))
        }

        findViewById<Button>(R.id.btnSaveSettings).setOnClickListener { saveSettings() }
        setupHelp()
        setupSections()
        findViewById<Button>(R.id.btnCreateCalendar).setOnClickListener { createLocalCalendar() }
        findViewById<Button>(R.id.btnOpenA11y).setOnClickListener {
            if (com.bellnote.service.ScreenCaptureService.isConnected()) {
                toast("截屏服务已经开着")
            } else if (!DeviceVendor.openAccessibility(this)) {
                toast("打不开无障碍页面，请手动到 设置→无障碍→Bellnote 截屏")
            }
        }
        findViewById<Button>(R.id.btnNotifPerm).setOnClickListener {
            if (!Permissions.hasPostNotifications(this)) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    requestNotifications.launch(Manifest.permission.POST_NOTIFICATIONS)
                } else {
                    toast("这个系统版本不用单独授权通知")
                }
            } else {
                // 通知权限有了不代表会弹窗：横幅是用户侧的开关，App 改不了，只能一键送过去
                if (com.bellnote.util.NotificationSettings.openAppNotificationSettings(this)) {
                    toast(getString(R.string.notif_banner_tip))
                } else {
                    toast("打不开系统通知设置，请手动到 设置 → 通知 → Bellnote")
                }
            }
        }
        findViewById<Button>(R.id.btnBatteryPerm).setOnClickListener {
            if (com.bellnote.service.HealthInspector.isIgnoringBatteryOptimizations(this)) {
                toast("已经在白名单里了")
            } else if (!DeviceVendor.openBattery(this)) {
                toast("打不开电池页面，请手动到 设置 → 电池 → 应用耗电管理")
            }
        }
        findViewById<Button>(R.id.btnAutostartPerm).setOnClickListener {
            if (!DeviceVendor.openAutostart(this)) {
                toast("打不开自启动页面，去系统设置里搜「自启动」")
            }
        }
        findViewById<Button>(R.id.btnSidebarEntry).setOnClickListener {
            val now = SidebarEntry.isEnabled(this)
            val next = SidebarEntry.setEnabled(this, !now)
            renderSidebarEntry()
            toast(getString(if (next) R.string.sidebar_entry_on_toast else R.string.sidebar_entry_off_toast))
        }
        renderSidebarEntry()

        findViewById<Button>(R.id.btnSidebarGuide).setOnClickListener {
            // 侧边栏只认「有桌面图标的应用」，所以先把入口显示出来，再直接送到侧边栏设置页，
            // 让用户在「全部」里把「Bellnote 截屏记」拖进去（不用自己去翻系统设置）。
            val alreadyShown = SidebarEntry.isEnabled(this)
            if (!alreadyShown) SidebarEntry.setEnabled(this, true)
            renderSidebarEntry()
            if (DeviceVendor.openSidebar(this)) {
                toast(
                    getString(
                        if (alreadyShown) R.string.sidebar_toast_open
                        else R.string.sidebar_toast_show_and_open
                    )
                )
            } else {
                // realme 实测：侧边栏设置页要求 oppo.permission.OPPO_COMPONENT_SAFE，第三方根本起不来，
                // 只能弹说明 + 把用户送到系统设置首页，别假装能一键跳过去。
                androidx.appcompat.app.AlertDialog.Builder(this)
                    .setTitle(getString(R.string.sidebar_howto_title))
                    .setMessage(getString(R.string.sidebar_entry_ready) + "\n\n" + DeviceVendor.sidebarGuide())
                    .setPositiveButton("去系统设置") { _, _ ->
                        if (!DeviceVendor.openSettingsHome(this)) toast("打不开系统设置，请手动打开")
                    }
                    .setNegativeButton("知道了", null)
                    .show()
            }
        }
        findViewById<Button>(R.id.btnTileGuide).setOnClickListener {
            androidx.appcompat.app.AlertDialog.Builder(this)
                .setTitle(getString(R.string.nav_tile))
                .setMessage(getString(R.string.tile_guide))
                .setPositiveButton("知道了", null)
                .show()
        }
        findViewById<Button>(R.id.btnCalendarPerm).setOnClickListener {
            if (Permissions.hasCalendar(this)) toast("日历权限已经有了")
            else requestCalendar.launch(
                arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)
            )
        }
        findViewById<Button>(R.id.btnAppDetail).setOnClickListener {
            SystemPages.openAppDetails(this)
        }

        loadCalendars()
    }

    // ---------------- 识别方式（本地规则 → 云端模型 / 本地模型） ----------------

    /**
     * 三个开关：总开关 + 文字 / 截图两条渠道。
     *
     * 总开关一关，下面两条自动灰掉——这样「关掉 AI」只有一个地方要记，
     * 不用让用户挨个去关两张卡。
     */
    private fun setupAiSwitches() {
        val cbMaster = findViewById<android.widget.CheckBox>(R.id.cbAiMaster)
        val cbText = findViewById<android.widget.CheckBox>(R.id.cbAiText)
        val cbImage = findViewById<android.widget.CheckBox>(R.id.cbAiImage)
        var rendering = false

        fun render() {
            rendering = true
            val allow = Prefs.aiAllowed(this)
            cbMaster.isChecked = allow
            cbText.isChecked = Prefs.aiTextEnabled(this)
            cbImage.isChecked = Prefs.aiImageEnabled(this)
            cbText.isEnabled = allow
            cbImage.isEnabled = allow
            cbText.alpha = if (allow) 1f else 0.45f
            cbImage.alpha = if (allow) 1f else 0.45f
            rendering = false
        }

        cbMaster.setOnCheckedChangeListener { _, checked ->
            if (rendering) return@setOnCheckedChangeListener
            Prefs.setAiAllowed(this, checked)
            render()
            renderEngineCards()
        }
        cbText.setOnCheckedChangeListener { _, checked ->
            if (rendering) return@setOnCheckedChangeListener
            Prefs.setAiTextEnabled(this, checked)
        }
        cbImage.setOnCheckedChangeListener { _, checked ->
            if (rendering) return@setOnCheckedChangeListener
            Prefs.setAiImageEnabled(this, checked)
        }
        render()
    }

    private fun setupEngineCards() {
        findViewById<View>(R.id.cardCloud).setOnClickListener {
            if (!Prefs.aiAllowed(this)) {
                toast("先打开上面的「允许用 AI 识别」")
                return@setOnClickListener
            }
            startActivity(Intent(this, CloudModelActivity::class.java))
        }
        findViewById<View>(R.id.cardLocal).setOnClickListener {
            if (!Prefs.aiAllowed(this)) {
                toast("先打开上面的「允许用 AI 识别」")
                return@setOnClickListener
            }
            startActivity(Intent(this, LocalModelActivity::class.java))
        }
        renderEngineCards()
    }

    /** 三张卡的亮/暗与状态：亮了=这一路会参与识别。 */
    private fun renderEngineCards() {
        val cloudOn = Prefs.cloudModelEnabled(this)
        val hasKey = Prefs.apiKey(this).isNotBlank()
        val localOn = Prefs.localModelEnabled(this)
        val localModel = LocalModels.selected(this)
        val localReady = LocalModels.isReady(this, localModel)

        lit(R.id.cardCloud, R.id.cardCloudCheck, R.id.tvCardCloudTitle, R.id.tvCardCloudState, cloudOn)
        lit(R.id.cardLocal, R.id.cardLocalCheck, R.id.tvCardLocalTitle, R.id.tvCardLocalState, localOn)

        findViewById<TextView>(R.id.tvCardCloudState).text = when {
            !cloudOn -> "未启用"
            !hasKey -> "已开 · 缺 Key"
            else -> "已启用 · ${Prefs.model(this)}"
        }
        findViewById<TextView>(R.id.tvCardLocalState).text = when {
            !localOn -> "未启用"
            !localReady -> "已开 · 未下载"
            else -> "已启用 · ${localModel.short}"
        }
    }

    /**
     * 点亮 = 整张卡填主题色、文字换成 onPrimary、右上角打勾。
     * 不用描边：深色配色下描边几乎看不出来，填色的开/关对比最直接。
     */
    private fun lit(cardId: Int, checkId: Int, titleId: Int, stateId: Int, on: Boolean) {
        findViewById<View>(cardId)
            .setBackgroundResource(if (on) R.drawable.bg_card_primary else R.drawable.bg_card)
        val titleColor = themeColor(if (on) R.attr.bnOnPrimary else R.attr.bnTextPrimary)
        val subColor = themeColor(if (on) R.attr.bnOnPrimary else R.attr.bnTextSecondary)
        findViewById<TextView>(titleId).setTextColor(titleColor)
        findViewById<TextView>(stateId).setTextColor(subColor)

        val check = findViewById<ImageView>(checkId)
        // 占位常驻（INVISIBLE 而不是 GONE），两张卡的标题宽度才一致
        check.visibility = if (on) View.VISIBLE else View.INVISIBLE
        check.imageTintList = android.content.res.ColorStateList.valueOf(titleColor)
    }

    private fun themeColor(attr: Int): Int {
        val value = android.util.TypedValue()
        return if (theme.resolveAttribute(attr, value, true)) value.data else android.graphics.Color.GRAY
    }

    /** 配色主题：选中即生效，直接 recreate 让整页换成新调色板。 */
    private fun setupThemeSpinner() {        val spinner = findViewById<Spinner>(R.id.spTheme)
        val palettes = ThemeManager.palettes
        spinner.adapter = ArrayAdapter(
            this,
            android.R.layout.simple_spinner_item,
            palettes.map { it.label }
        ).also { it.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item) }
        val current = Prefs.theme(this)
        spinner.setSelection(palettes.indexOfFirst { it.id == current }.coerceAtLeast(0))
        var initial = true
        spinner.onItemSelectedListener = object : AdapterView.OnItemSelectedListener {
            override fun onItemSelected(parent: AdapterView<*>?, view: android.view.View?, position: Int, id: Long) {
                if (initial) {
                    initial = false
                    return
                }
                val picked = palettes.getOrNull(position) ?: return
                if (picked.id == Prefs.theme(this@SettingsActivity)) return
                Prefs.setTheme(this@SettingsActivity, picked.id)
                ThemeManager.scheduleLauncherIcon()
                toast("已换成「${picked.label}」")
                recreate()
            }

            override fun onNothingSelected(parent: AdapterView<*>?) = Unit
        }
    }

    /** 明暗：跟随系统 / 浅色 / 深色。选中即生效，AppCompat 会自己重建页面。 */
    private fun setupThemeModeSpinner() {
        val spinner = findViewById<Spinner>(R.id.spThemeMode)
        val modes = ThemeManager.nightModes
        spinner.adapter = ArrayAdapter(
            this,
            android.R.layout.simple_spinner_item,
            modes.map { it.label }
        ).also { it.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item) }
        val current = Prefs.themeMode(this)
        spinner.setSelection(modes.indexOfFirst { it.id == current }.coerceAtLeast(0))
        var initial = true
        spinner.onItemSelectedListener = object : AdapterView.OnItemSelectedListener {
            override fun onItemSelected(parent: AdapterView<*>?, view: android.view.View?, position: Int, id: Long) {
                if (initial) {
                    initial = false
                    return
                }
                val picked = modes.getOrNull(position) ?: return
                if (picked.id == Prefs.themeMode(this@SettingsActivity)) return
                Prefs.setThemeMode(this@SettingsActivity, picked.id)
                ThemeManager.applyNightMode(this@SettingsActivity)
                toast("外观：${picked.label}")
            }

            override fun onNothingSelected(parent: AdapterView<*>?) = Unit
        }
    }

    /**
     * 进度条形态：整卡铺色 / 条状。
     * 首页在 onResume 会重新绑定，所以选完返回就生效。
     */
    private fun setupEndedStyleSpinner() {
        val spinner = findViewById<Spinner>(R.id.spEndedStyle)
        val styles = listOf(
            Prefs.ENDED_STYLE_WASH to "整卡铺色",
            Prefs.ENDED_STYLE_BAR to "条状进度条"
        )
        spinner.adapter = ArrayAdapter(
            this,
            android.R.layout.simple_spinner_item,
            styles.map { it.second }
        ).also { it.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item) }
        spinner.setSelection(
            styles.indexOfFirst { it.first == Prefs.endedStyle(this) }.coerceAtLeast(0)
        )
        var initial = true
        spinner.onItemSelectedListener = object : AdapterView.OnItemSelectedListener {
            override fun onItemSelected(
                parent: AdapterView<*>?,
                view: android.view.View?,
                position: Int,
                id: Long
            ) {
                if (initial) {
                    initial = false
                    return
                }
                val picked = styles.getOrNull(position) ?: return
                if (picked.first == Prefs.endedStyle(this@SettingsActivity)) return
                Prefs.setEndedStyle(this@SettingsActivity, picked.first)
            }

            override fun onNothingSelected(parent: AdapterView<*>?) = Unit
        }
    }

    /** 从子页面回来时刷新识别卡片（开关、缺 Key、模型下载状态都可能变了）。 */
    override fun onResume() {
        super.onResume()
        // 配置码可能刚把配色换掉，这一页还披着旧 overlay，重建一次才看得到
        if (ThemeManager.refreshIfNeeded(this)) {
            recreate()
            return
        }
        renderNtfyEntry()
        renderEngineCards()
        renderSyncEntry()
    }





    /** 分级目录：四个分组都是收起的，点标题才展开。 */
    private fun setupSections() {
        // 每次打开都从全收起开始，不记住上次的展开状态
        bindSection(R.id.headEngine, R.id.groupEngine, R.id.arrowEngine)
        bindSection(R.id.headInput, R.id.groupInput, R.id.arrowInput)
        bindSection(R.id.headCalendar, R.id.groupCalendar, R.id.arrowCalendar)
        bindSection(R.id.headBackup, R.id.groupBackup, R.id.arrowBackup)
        bindSection(R.id.headSync, R.id.groupSync, R.id.arrowSync)
        bindSection(R.id.headAppearance, R.id.groupAppearance, R.id.arrowAppearance)
        bindSection(R.id.headVersion, R.id.groupVersion, R.id.arrowVersion)
        bindSection(R.id.headDiagnostics, R.id.groupDiagnostics, R.id.arrowDiagnostics)
    }

    private fun bindSection(headId: Int, groupId: Int, arrowId: Int) {
        val group = findViewById<View>(groupId)
        val head = findViewById<View>(headId)
        val arrow = findViewById<android.widget.ImageView>(arrowId)
        var open = false
        group.visibility = View.GONE
        arrow.rotation = 0f
        head.setOnClickListener {
            open = !open
            // 高度动画：以前直接 VISIBLE/GONE 是一刀切，页面上像「闪」了一下
            com.bellnote.util.Expand.setExpanded(group, open)
            arrow.animate()
                .rotation(if (open) 90f else 0f)
                .setDuration(150L)
                .setInterpolator(android.view.animation.DecelerateInterpolator())
                .start()
            if (open) bringSectionIntoView(head, group)
        }
    }

    /**
     * 展开后如果这一组的下半截还在屏幕外，就把标题滚到顶部附近——
     * 否则点下去内容全在视野下面，看着像「点了没反应」。
     */
    private fun bringSectionIntoView(head: View, group: View) {
        val scroll = findViewById<android.widget.ScrollView>(R.id.settingsScroll) ?: return
        // 等高度动画走完再算位置，否则拿到的还是展开前的高度
        head.postDelayed({
            val visibleBelow = scroll.height - (head.top - scroll.scrollY) - head.height
            if (group.height > visibleBelow) {
                val density = resources.displayMetrics.density
                scroll.smoothScrollTo(0, (head.top - 8 * density).toInt().coerceAtLeast(0))
            }
        }, 200L)
    }

    /** 每个分组的问号：把原来铺在页面上的长说明收进弹窗。 */
    private fun setupHelp() {
        help(R.id.btnHelpEntry, "其他入口", "除了首页输入框，还有两条更快的路：\n\n" +
            "· 侧边栏：系统侧边栏只能手动添加 App，而且只认「有桌面图标的应用」。点「加入侧边栏」会先显示出「Bellnote 截屏记」" +
            "并打开侧边栏设置，在「全部」里把它拖进去；加好后回来点「隐藏桌面入口」，桌面就不多图标，侧边栏那个入口照常能用。\n" +
            "· 通知栏：下拉通知栏点「记一条」，直接回首页并聚焦输入框。")

        help(R.id.btnHelpA11y, "系统权限", "· 权限分级：日历读写是必需项；通知建议开启；读取相册、截屏服务和电池白名单/自启动按需可选，不开也能手动截图/分享记待办。\n" +
            "· 截屏服务（无障碍，可选）：只影响从系统侧边栏点一下自动截屏，不读输入内容；不开也能手动截图识别或分享记待办。\n" +
            "· 通知（建议）：光有「允许通知」还不够，系统里还得开「横幅通知」（或把重要程度调高），截图提醒、待办回执才会弹窗。\n" +
            "  这个开关 App 自己改不了，点上面的「通知权限」按钮会直接跳到系统通知页。\n" +
            "· 电池白名单/自启动（可选，只在 ntfy 后台推送时用）；推送本身不需要任何系统权限：Bellnote 自己定时去 ntfy 服务器拉。")

        help(R.id.btnHelpReconcile, "对账", "定时把本地的待办清单和系统日历对一遍，" +
            "发现「清单有、日历没有」「日历被删了」「时间被改了」会提醒你。\n\n" +
            "· 通知开关：控制对账发现问题时要不要弹提醒。\n" +
            "· 立即对账：不看间隔，马上跑一次。")


        help(R.id.btnHelpBackup, "备份", "· 导出 .ics：把 Bellnote 里记的待办导成日历文件，可以导进别的日历 App。\n" +
            "· 备份账本：导出 JSON（待办 + 它们和系统日历事件的对应关系），换机或重装后拿来核对，不会自动还原。\n" +
            "· 生成 / 导入配置码：把「配色主题 + ntfy 主题」编成一串字发给朋友，她粘贴后一次设好；\n" +
            "  这串码不含 API Key，也不含任何待办。")
    }

    private fun help(buttonId: Int, title: String, message: String) {
        findViewById<View>(buttonId).setOnClickListener {
            androidx.appcompat.app.AlertDialog.Builder(this)
                .setTitle(title)
                .setMessage(message)
                .setPositiveButton("知道了", null)
                .show()
        }
    }

    /** 设置页的跨设备同步状态摘要（默认关闭，或已开启 + 冲突数）。 */
    private fun renderSyncEntry() {
        val line = findViewById<TextView>(R.id.tvSyncSummary)
        line.text = try {
            com.bellnote.sync.SyncEngine.summaryText(this)
        } catch (e: Exception) {
            "未开启（默认关闭）。可选仅 Bellnote 或系统日历全部待办（可写日历、今天起未结束）。"
        }
    }

    /** 状态行只在启用了 ntfy 时出现；没启用就完全不占地方。 */
    private fun renderNtfyEntry() {
        val on = Prefs.ntfyEnabled(this)
        val hasTopic = Prefs.ntfyTopic(this).isNotBlank()
        val line = findViewById<TextView>(R.id.tvNtfySummary)
        line.visibility = if (on) View.VISIBLE else View.GONE
        if (on) {
            line.text = if (hasTopic) {
                "已开启：电脑上的待办会同步进日历"
            } else {
                "已开启，还没填主题"
            }
        }
    }

    /** 间隔做成选项，避免手输数字；当前值不在列表里时补进去，不动用户已有设置。 */
    private fun setupIntervalSpinner() {
        val presets = listOf(15, 30, 45, 60, 90, 120, 180, 1440)
        val current = Prefs.reconcileInterval(this)
        intervalValues = (presets + current).distinct().sorted()
        spReconcileInterval.adapter = ArrayAdapter(
            this,
            android.R.layout.simple_spinner_item,
            intervalValues.map { intervalLabel(it) }
        ).also { it.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item) }
        spReconcileInterval.setSelection(intervalValues.indexOf(current).coerceAtLeast(0))
    }

    private fun intervalLabel(minutes: Int): String = when {
        minutes >= 1440 && minutes % 1440 == 0 -> "每天一次（${minutes / 1440} 天）"
        minutes >= 60 && minutes % 60 == 0 -> "${minutes / 60} 小时"
        else -> "$minutes 分钟"
    }

    private fun loadCalendars() {
        if (!Permissions.hasCalendar(this)) {
            spCalendar.adapter = ArrayAdapter(
                this, android.R.layout.simple_spinner_item, listOf("（先授权日历权限）")
            )
            tvCalendarHint.text = "读不到日历列表：先点下面的「日历读写权限」"
            requestCalendar.launch(
                arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)
            )
            return
        }
        Thread {
            val list = repository.listCalendars()
            runOnUiThread {
                calendars = list
                val names = if (list.isEmpty()) listOf("（没有可写日历）")
                else list.map { "${it.displayName}" + if (it.accountName.isBlank()) "" else "（${it.accountName}）" }
                spCalendar.adapter = ArrayAdapter(
                    this, android.R.layout.simple_spinner_item, names
                ).also { it.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item) }
                val saved = Prefs.calendarId(this)
                val index = list.indexOfFirst { it.id == saved }
                if (index >= 0) spCalendar.setSelection(index)
                tvCalendarHint.text = if (list.isEmpty()) {
                    "读不到可写日历（不少系统不自带可写的日历账号）：点下面「创建本地日历」"
                } else {
                    "共 ${list.size} 个可写日历，收到通知后写到选中的这个"
                }
            }
        }.start()
    }




    /** 桌面入口开关的文案跟着实际状态走。 */
    private fun renderSidebarEntry() {
        val shown = SidebarEntry.isEnabled(this)
        findViewById<Button>(R.id.btnSidebarEntry).text = getString(
            if (shown) R.string.sidebar_entry_hide else R.string.sidebar_entry_show
        )
    }

    private fun versionLabel(): String = try {
        val info = packageManager.getPackageInfo(packageName, 0)
        val code = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toLong()
        }
        "Bellnote v${info.versionName}（构建 $code）"
    } catch (e: Exception) {
        "Bellnote"
    }

    private fun createLocalCalendar() {
        if (!Permissions.hasCalendar(this)) {
            toast("先给日历权限，再点一次")
            requestCalendar.launch(
                arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)
            )
            return
        }
        Thread {
            val id = repository.createLocalCalendar("待办")
            runOnUiThread {
                if (id > 0) {
                    Prefs.setCalendarId(this, id)
                    toast("已创建「待办」本地日历并设为目标日历")
                    loadCalendars()
                } else {
                    toast("创建失败（系统拒绝了）：可装个支持本地日历的日历 App 再试")
                }
            }
        }.start()
    }

    private fun saveSettings() {
        val remindText = etRemind.text.toString()
        val minutes = remindText.split(',', '，', ' ', '、')
            .mapNotNull { it.trim().toIntOrNull() }
            .filter { it > 0 }
            .distinct()
            .take(Prefs.MAX_REMINDERS)
        val effective = minutes.ifEmpty { listOf(1440, 60) }
        Prefs.setRemindMinutes(this, effective)
        Prefs.setShowDayProgress(this, cbDayProgress.isChecked)
        Prefs.setShotWatchEnabled(this, cbShotWatch.isChecked)
        if (cbShotWatch.isChecked) {
            // 打开截图监听时才要相册权限，没给就当场问一次
            if (Permissions.hasMediaImages(this)) ScreenshotWatcher.ensureStarted(this)
            else requestMediaPermission()
        }

        val interval = intervalValues.getOrNull(spReconcileInterval.selectedItemPosition)
            ?: Prefs.DEFAULT_RECONCILE_INTERVAL
        Prefs.setReconcileEnabled(this, cbReconcile.isChecked)
        Prefs.setReconcileNotify(this, cbReconcileNotify.isChecked)
        Prefs.setReconcileInterval(this, interval)
        ReconcileScheduler.sync(this)

        val index = spCalendar.selectedItemPosition
        if (index in calendars.indices) {
            Prefs.setCalendarId(this, calendars[index].id)
        }
        val reconcileText = if (cbReconcile.isChecked) {
            "${intervalLabel(Prefs.reconcileInterval(this))}对账一次"
        } else {
            "定时对账已关"
        }
        toast("设置已保存（提醒：${effective.joinToString(" / ")} 分钟前；$reconcileText）")
        finish()
    }




    /** 导出账本为 .ics（走系统文件选择器，不用存储权限）。 */
    private fun exportIcs() {
        Thread {
            val items = TodoStore(this).all()
            pendingExport = IcsExport.build(items)
            runOnUiThread {
                if (items.isEmpty()) {
                    toast("账本是空的，没什么可导出")
                    return@runOnUiThread
                }
                createIcs.launch("bellnote-${stampForFile()}.ics")
            }
        }.start()
    }

    private fun backupLedger() {
        Thread {
            val items = TodoStore(this).all()
            pendingExport = LedgerBackup.toJson(items)
            runOnUiThread {
                createJson.launch("bellnote-ledger-${stampForFile()}.json")
            }
        }.start()
    }

    private fun stampForFile(): String =
        java.text.SimpleDateFormat("yyyyMMdd-HHmm", java.util.Locale.CHINA)
            .format(java.util.Date())

    private fun writeExport(uri: android.net.Uri?) {
        val content = pendingExport
        if (uri == null || content == null) return
        try {
            contentResolver.openOutputStream(uri)?.use { it.write(content.toByteArray(Charsets.UTF_8)) }
            toast("已导出")
        } catch (e: Exception) {
            toast("导出失败：${e.message ?: e.javaClass.simpleName}")
        } finally {
            pendingExport = null
        }
    }

    private fun showCrashLog() {
        val text = CrashLog.read(this)
        if (text.isNullOrBlank()) {
            toast("没有崩溃记录：后台被系统杀不会留痕，那种情况看首页的补查/对账状态")
            return
        }
        androidx.appcompat.app.AlertDialog.Builder(this)
            .setTitle("最近的崩溃")
            .setMessage(text.take(4000))
            .setPositiveButton("知道了", null)
            .setNeutralButton("清空") { _, _ ->
                CrashLog.clear(this)
                toast("已清空")
            }
            .show()
    }

    private fun requestMediaPermission() {        if (Permissions.hasMediaImages(this)) {
            toast(getString(R.string.shot_saved))
            return
        }
        val permission = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_IMAGES
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }
        requestMedia.launch(permission)
    }

    override fun onOptionsItemSelected(item: MenuItem): Boolean {
        if (handleHomeUp(item)) return true
        return super.onOptionsItemSelected(item)
    }

    private fun toast(message: String) {
        Toast.makeText(this, message, Toast.LENGTH_SHORT).show()
    }
}
