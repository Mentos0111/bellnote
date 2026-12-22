package com.bellnote.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.text.InputType
import android.view.MenuItem
import android.view.View
import android.widget.Button
import android.widget.EditText
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.RadioButton
import android.widget.TextView
import android.widget.Toast
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import com.bellnote.R
import com.bellnote.sync.PairCode
import com.bellnote.sync.SyncAccessRules
import com.bellnote.sync.SyncEngine
import com.bellnote.sync.SyncFormatException
import com.bellnote.sync.SyncLimits
import com.bellnote.sync.SyncOps
import com.bellnote.sync.SyncRole
import com.bellnote.sync.SyncScope
import com.bellnote.sync.SyncSpaceName
import com.bellnote.util.Expand
import com.bellnote.util.NtfyEndpoint
import com.bellnote.util.ThemeManager
import com.bellnote.util.enableHomeUp
import com.bellnote.util.handleHomeUp
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 跨设备同步页（联网中转 + 离线同步包）。
 * 沿用设置页的主题/按钮/字体/间距，不改首页视觉。
 *
 * M4：数据库 / 日历 / 加密等重活全部丢给 SyncOps（单一后台线程 + 串行）；
 * 主线程只读缓存的 status / pairCode 来渲染，绝不在主线程扫版本表。
 */
class SyncActivity : AppCompatActivity() {

    private val PRIVACY_TEXT = "隐私：同步默认关闭。开启后只在打开 App、保存或点「立即同步」时，把端到端加密的同步快照经你选的 ntfy 服务器短期中转（服务器只看到随机主题和密文，看不到标题、备注、地点和钥匙）。它不是云端长期备份：设备都离线或清掉数据时无法找回。只有你在编辑页勾选同步的事项才会进同步包；参会人、组织者、邀请、通知、颜色、附件、时区细节和账号信息不传。收到的系统日程只写本机独立日历「同步日程」，不写进任何邮箱 / Google 账号。不会自动同步设置或 AI Key。离线同步包照旧可用。"

    private lateinit var engine: SyncEngine
    private var busy = false
    private var syncing = false
    private var status: SyncEngine.Status? = null
    private var pairCode: String? = null

    private val createDocument = registerForActivityResult(
        ActivityResultContracts.CreateDocument("application/octet-stream")
    ) { uri -> onExportUri(uri) }

    private val openDocument = registerForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri -> if (uri != null) onImportUri(uri) }

    override fun onCreate(savedInstanceState: Bundle?) {
        ThemeManager.apply(this)
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_sync)
        enableHomeUp()
        title = "跨设备同步"
        engine = SyncEngine(this)

        findViewById<EditText>(R.id.etServer).setText(NtfyEndpoint.DEFAULT)
        findViewById<Button>(R.id.btnCreateSpace).setOnClickListener { onCreateSpace() }
        findViewById<Button>(R.id.btnJoinSpace).setOnClickListener { showJoinDialog() }
        findViewById<Button>(R.id.btnConflicts).setOnClickListener {
            startActivity(Intent(this, SyncConflictActivity::class.java))
        }
        findViewById<Button>(R.id.btnCopyCode).setOnClickListener { copyCode() }
        findViewById<Button>(R.id.btnShareCode).setOnClickListener { shareCode() }
        findViewById<Button>(R.id.btnExportPackage).setOnClickListener {
            if (busy) return@setOnClickListener
            createDocument.launch("bellnote-sync-${stampForFile()}.bnsync")
        }
        findViewById<Button>(R.id.btnImportPackage).setOnClickListener {
            if (busy) return@setOnClickListener
            openDocument.launch(arrayOf("*/*"))
        }
        findViewById<Button>(R.id.btnDisableSync).setOnClickListener { confirmDisable() }
        findViewById<Button>(R.id.btnSyncNow).setOnClickListener { startNetSync() }
        findViewById<Button>(R.id.btnRenameSpace).setOnClickListener { promptRenameSpace() }
        findViewById<Button>(R.id.btnRenameDevice).setOnClickListener { promptRenameDevice() }
        findViewById<Button>(R.id.btnRejoinNewCode).setOnClickListener { promptRejoin() }
        findViewById<Button>(R.id.btnExitSpace).setOnClickListener { confirmExit() }
        findViewById<Button>(R.id.btnRotateLeft).setOnClickListener { confirmRotateLeft() }
        findViewById<Button>(R.id.btnExitSpacePending).setOnClickListener { confirmExit() }
        bindFold(R.id.headPair, R.id.groupPair, R.id.arrowPair)
        bindFold(R.id.headOffline, R.id.groupOffline, R.id.arrowOffline)
        bindFold(R.id.headSettings, R.id.groupSettings, R.id.arrowSettings)
        bindFold(R.id.headDanger, R.id.groupDanger, R.id.arrowDanger)
        bindFold(R.id.headAbout, R.id.groupAbout, R.id.arrowAbout)
        bindFold(R.id.headServer, R.id.groupServer, R.id.arrowServer)
        bindFold(R.id.headPrivacyIntro, R.id.tvPrivacyIntro, R.id.arrowPrivacyIntro)
        findViewById<TextView>(R.id.tvPrivacy).text = PRIVACY_TEXT
        findViewById<TextView>(R.id.tvPrivacyIntro).text = PRIVACY_TEXT
    }

    /** 折叠一个分组：与设置页一样用 Expand.setExpanded 做高度动画 + 箭头旋转。 */
    private fun bindFold(headId: Int, groupId: Int, arrowId: Int) {
        val head = findViewById<View>(headId)
        val group = findViewById<View>(groupId)
        val arrow = findViewById<ImageView>(arrowId)
        var open = false
        group.visibility = View.GONE
        arrow.rotation = 0f
        head.setOnClickListener {
            open = !open
            Expand.setExpanded(group, open)
            arrow.animate().rotation(if (open) 90f else 0f).setDuration(150L).start()
        }
    }

    // ---------------- 空间名 / 设备列表 / 角色 / 真吊销 ----------------

    private fun runOp(label: String, after: (() -> Unit)? = null, op: () -> Unit) {
        if (busy) return
        busy = true
        SyncOps.run {
            try {
                op()
                runOnUiThread {
                    busy = false
                    if (isFinishing || isDestroyed) return@runOnUiThread
                    reloadOnBackground(after)
                }
            } catch (e: SyncFormatException) {
                runOnUiThread {
                    busy = false
                    if (!isFinishing && !isDestroyed) toast("$label：" + SyncEngine.userMessage(e.code))
                }
            } catch (e: Exception) {
                runOnUiThread {
                    busy = false
                    if (!isFinishing && !isDestroyed) toast("$label：" + e.javaClass.simpleName)
                }
            }
        }
    }

    private fun promptText(title: String, hint: String, initial: String, limit: Int, onOk: (String) -> Unit) {
        val input = EditText(this).apply {
            setText(initial)
            this.hint = hint
            inputType = InputType.TYPE_CLASS_TEXT
            isSingleLine = true
            setSelection(text.length)
        }
        AlertDialog.Builder(this)
            .setTitle(title)
            .setView(input)
            .setPositiveButton("确定") { _, _ -> onOk(input.text.toString()) }
            .setNegativeButton("取消", null)
            .show()
    }

    private fun promptRenameSpace() {
        val st = status ?: return
        if (!SyncAccessRules.canRenameSpace(st.role)) {
            toast("只有域主能改空间名")
            return
        }
        promptText("改空间名（1～${SyncSpaceName.MAX_LENGTH} 字）", "空间名", st.spaceName, SyncSpaceName.MAX_LENGTH) { raw ->
            val valid = SyncSpaceName.valid(raw)
            if (valid == null) {
                toast("空间名要 1～${SyncSpaceName.MAX_LENGTH} 个字，不能为空或含控制字符")
            } else {
                runOp("改名失败") { engine.renameSpace(valid) }
            }
        }
    }

    private fun promptRenameDevice() {
        val st = status ?: return
        promptText("改本机设备名（1～24 字）", "设备名", st.myDeviceName, 24) { raw ->
            if (com.bellnote.sync.SyncDeviceName.valid(raw) == null) {
                toast("设备名要 1～24 个字，不能为空或含控制字符")
            } else {
                runOp("改名失败") { engine.renameDevice(raw) }
            }
        }
    }

    private fun promptRejoin() {
        val input = EditText(this).apply {
            hint = "粘贴域主换锁后给的新配对码"
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or
                InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            minLines = 3
        }
        AlertDialog.Builder(this)
            .setTitle("用新配对码重新加入（本机数据保留）")
            .setMessage("域主移出设备 / 换锁后，其余设备要用新配对码重新加入才能继续同步；本机待办、勾选设置全部保留。旧码已经作废。")
            .setView(input)
            .setPositiveButton("重新加入") { _, _ ->
                runOp("重新加入失败") { engine.rejoinSpace(input.text.toString()) }
            }
            .setNegativeButton("取消", null)
            .show()
    }

    private fun confirmExit() {
        val st = status ?: return
        if (!SyncAccessRules.canExit(st.role)) {
            val msg = if (st.devices.size <= 1) {
                "域主必须先转让域主才能退出；这个空间只剩你这一台设备，可以改点「停用同步」。"
            } else {
                "域主必须先转让域主才能退出。请先在设备列表里把域主转让给别的设备，再退出（退出后你会变成管理者）。"
            }
            AlertDialog.Builder(this).setTitle("域主不能直接退出").setMessage(msg)
                .setPositiveButton("知道了", null).show()
            return
        }
        AlertDialog.Builder(this)
            .setTitle("退出这个空间？")
            .setMessage(
                "退出后：本机立即停用同步并保留所有本机待办/日历（勾选会清空）；会把「我已退出」公告发给域主，" +
                    "域主需要换锁、其余设备用新配对码重新加入；旧码作废。想回来只能由域主用新配对码重新邀请。"
            )
            .setPositiveButton("退出") { _, _ ->
                if (busy) return@setPositiveButton
                busy = true
                SyncOps.run {
                    var notified = false
                    var err: String? = null
                    try {
                        notified = engine.exitSpace()
                    } catch (e: SyncFormatException) {
                        err = e.code
                    } catch (e: Exception) {
                        err = e.javaClass.simpleName
                    }
                    runOnUiThread {
                        busy = false
                        if (isFinishing || isDestroyed) return@runOnUiThread
                        status = null
                        pairCode = null
                        render()
                        when {
                            err != null -> toast("退出失败：" + SyncEngine.userMessage(err))
                            notified -> toast("已退出并停用本机同步；已通知域主换锁。本机数据保留")
                            else -> toast("已退出并停用本机同步，本机数据保留；但退出公告没发出去，请当面让域主换锁")
                        }
                        reloadOnBackground()
                    }
                }
            }
            .setNegativeButton("取消", null)
            .show()
    }

    private fun confirmRotateLeft() {
        val st = status ?: return
        if (st.leftDevices.isEmpty()) return
        AlertDialog.Builder(this)
            .setTitle("立即换锁（重新配对）？")
            .setMessage(
                "会立刻换新钥匙、新中转主题、新配对码，并移除已退出的设备。旧配对码和旧钥匙随即失效；" +
                    "其余设备必须用新配对码重新加入（本机数据保留）才能继续同步。空间名、设备名单、各自本机数据都保留。"
            )
            .setPositiveButton("换锁") { _, _ ->
                runOp("换锁失败", { showRotatedDialog() }) { engine.rotateForLeftDevices() }
            }
            .setNegativeButton("取消", null)
            .show()
    }

    private fun showRotatedDialog() {
        AlertDialog.Builder(this)
            .setTitle("已换锁：旧配对码作废")
            .setMessage(
                "新的配对码已经显示在本页。请把新配对码当面给其余还在的设备，让它们在「跨设备同步 → 用域主的新配对码重新加入（保留本机数据）」里粘贴；" +
                    "本机数据、空间名、设备名单保留；旧设备解不开新内容。"
            )
            .setPositiveButton("复制新配对码") { _, _ -> copyCode() }
            .setNegativeButton("知道了", null)
            .show()
    }

    private fun showDeviceActions(deviceId: String, label: String, role: SyncRole) {
        val st = status ?: return
        if (!SyncAccessRules.canManageDevices(st.role)) {
            toast("只有域主能管理设备")
            return
        }
        val actions = ArrayList<Pair<String, () -> Unit>>()
        if (role != SyncRole.MEMBER) actions.add("设为成员" to { runOp("操作失败") { engine.assignRole(deviceId, SyncRole.MEMBER) } })
        if (role != SyncRole.ADMIN) actions.add("设为管理者" to { runOp("操作失败") { engine.assignRole(deviceId, SyncRole.ADMIN) } })
        actions.add("改设备显示名" to {
            promptText("改设备显示名（1～24 个字）", "设备显示名", label, 24) { raw ->
                runOp("改设备显示名失败") { engine.renameDeviceByOwner(deviceId, raw) }
            }
        })
        actions.add("转让域主（原域主变管理者）" to { confirmTransfer(deviceId, label) })
        actions.add("移出设备并换锁（旧码作废）" to { confirmRemove(deviceId, label) })
        AlertDialog.Builder(this)
            .setTitle("管理设备：$label（${role.label}）")
            .setItems(actions.map { it.first }.toTypedArray()) { _, which -> actions[which].second() }
            .setNegativeButton("取消", null)
            .show()
    }

    private fun confirmTransfer(deviceId: String, label: String) {
        AlertDialog.Builder(this)
            .setTitle("把域主转让给「$label」？")
            .setMessage("转让后对方成为域主，你变成管理者。域主管理空间名、设备、角色和转让；这个操作会同步到所有设备。")
            .setPositiveButton("转让") { _, _ -> runOp("转让失败") { engine.transferOwner(deviceId) } }
            .setNegativeButton("取消", null)
            .show()
    }

    private fun confirmRemove(deviceId: String, label: String) {
        AlertDialog.Builder(this)
            .setTitle("移出设备「$label」并换锁？")
            .setMessage(
                "移出后立刻换新钥匙 + 新中转主题 + 新配对码（旧码作废）。空间名、设备名单、各自本机数据保留；" +
                    "其余设备都要用新配对码重新加入才能继续同步。被移出的设备解不开新内容，它以前建的事项留在空间由域主接管，" +
                    "它本机那份保留不远程删除。安全边界：这防误操作和普通成员乱改，不防故意改客户端作弊。"
            )
            .setPositiveButton("移出并换锁") { _, _ ->
                runOp("移出失败", { showRotatedDialog() }) { engine.removeDevice(deviceId) }
            }
            .setNegativeButton("取消", null)
            .show()
    }

    private fun renderDevices(st: SyncEngine.Status) {
        val box = findViewById<LinearLayout>(R.id.llDevices)
        box.removeAllViews()
        val devices = st.devices.sortedWith(
            compareBy<com.bellnote.sync.SpaceDevice> { it.role != SyncRole.OWNER }
                .thenBy { it.role == SyncRole.PENDING }
                .thenBy { it.deviceId }
        )
        val dupNames = devices.groupingBy { it.name }.eachCount()
        for (d in devices) {
            val isSelf = d.deviceId == st.myDeviceId
            val left = d.deviceId in st.leftDevices
            val name = d.name.ifBlank { "未命名设备" }
            val shortId = "（${d.deviceId.take(4)}）"
            val title = buildString {
                append(name)
                if ((dupNames[d.name] ?: 0) > 1) append(shortId)
                if (isSelf) append(" · 本机")
                append(" · ").append(if (left) "已退出" else d.role.label)
            }
            val last = if (d.lastSyncAt > 0) "最近同步 ${formatTime(d.lastSyncAt)}" else "还没同步过"
            val row = TextView(this).apply {
                text = "$title\n$last"
                textSize = 14f
                if (left) setTextColor(android.graphics.Color.parseColor("#C62828"))
                setPadding(0, dp(10), 0, dp(10))
                setOnClickListener {
                    if (isSelf) {
                        toast("这是本机；可用「改本机名」改名，转让/移出请对别的设备操作")
                    } else if (left) {
                        if (st.role == SyncRole.OWNER) toast("这台设备已退出：点上面的「立即换锁」把它移出并换锁")
                        else toast("这台设备已退出")
                    } else {
                        showDeviceActions(d.deviceId, name, d.role)
                    }
                }
            }
            box.addView(row)
        }
        if (devices.isEmpty()) {
            box.addView(TextView(this).apply { text = "还没有设备"; textSize = 13f })
        }
    }

    override fun onResume() {
        super.onResume()
        reloadOnBackground()
    }

    /**
     * 所有读状态 / 恢复的活都在 SyncOps 后台线程做（M4）：
     * 先幂等补齐（H4：打开页面也能自愈），再把结果 post 回主线程渲染。
     */
    private fun reloadOnBackground(after: (() -> Unit)? = null) {
        SyncOps.run {
            try {
                engine.recoverAll()
            } catch (e: Exception) {
                // 下次再打开 / 下次对账会重试
            }
            val st = try {
                engine.status()
            } catch (e: Exception) {
                null
            }
            val code = if (st?.enabled == true) {
                try {
                    engine.pairCode()
                } catch (e: Exception) {
                    null
                }
            } else {
                null
            }
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                status = st
                pairCode = code
                render()
                after?.invoke()
            }
        }
    }

    private fun render() {
        val st = status ?: return
        findViewById<View>(R.id.groupDisabled).visibility = if (st.enabled) View.GONE else View.VISIBLE
        findViewById<View>(R.id.groupEnabled).visibility = if (st.enabled) View.VISIBLE else View.GONE
        findViewById<View>(R.id.tvSyncIntro).visibility = if (st.enabled) View.GONE else View.VISIBLE
        if (!st.enabled) return

        val pending = st.role == SyncRole.PENDING
        findViewById<View>(R.id.groupPending).visibility = if (pending) View.VISIBLE else View.GONE
        findViewById<View>(R.id.groupNormal).visibility = if (pending) View.GONE else View.VISIBLE
        if (pending) return

        findViewById<TextView>(R.id.tvSyncState).text = "同步已开启 · 端到端加密"
        findViewById<TextView>(R.id.tvSpaceName).text = st.spaceName.ifBlank { "未命名空间" }
        findViewById<TextView>(R.id.tvRoleLine).text = buildString {
            append("我的角色：").append(st.role.label)
            append(" · 本机：").append(st.myDeviceName.ifBlank { "未命名设备" })
            append("（").append(st.myDeviceId.take(6)).append("…）")
            if (st.legacyClaim) append(" · 老空间迁移中")
        }
        findViewById<TextView>(R.id.tvSyncScope).text = buildString {
            append("每条事项在编辑页单独勾选是否同步（新建默认不勾；不勾 = 仅本机，不进入任何同步包）。")
            append("勾上后可选发给全部设备或指定设备；创建者的设备永远保留原件。")
            if (st.scope == SyncScope.ALL_CALENDAR) {
                append("\n这个空间还包含系统日历事项（同样默认不勾，勾了才同步；含参会人的只读单向，不回写原账号）。")
            } else {
                append("\n这个空间是旧范围「仅 Bellnote 账本」迁过来的，旧配对码仍可用；系统日历事项不在这个空间里。")
            }
        }
        findViewById<TextView>(R.id.tvSpaceDetail).text = buildString {
            append("空间号：").append(st.spaceId.take(8)).append("…")
            append("\n服务器：").append(st.server)
            append("\n同步版本：").append(st.versionCount).append(" 个")
            append("\n换锁代数：").append(st.epoch)
        }
        val ownerOnly = SyncAccessRules.canRenameSpace(st.role)
        findViewById<Button>(R.id.btnRenameSpace).visibility = if (ownerOnly) View.VISIBLE else View.GONE
        findViewById<Button>(R.id.btnRotateLeft).visibility =
            if (ownerOnly && st.leftDevices.isNotEmpty()) View.VISIBLE else View.GONE
        val exitBtn = findViewById<Button>(R.id.btnExitSpace)
        exitBtn.text = if (st.role == SyncRole.OWNER) "退出这个空间（域主须先转让）" else "退出这个空间"
        renderDevices(st)
        findViewById<TextView>(R.id.tvDevicesTitle).text = "设备（${st.devices.size} 台）"
        val devicesHint = findViewById<TextView>(R.id.tvDevicesHint)
        if (st.role == SyncRole.OWNER) {
            devicesHint.visibility = View.VISIBLE
            devicesHint.text = "点一台其他设备可改角色、转让域主或移出并换锁。"
        } else {
            devicesHint.visibility = View.GONE
        }
        val last = findViewById<TextView>(R.id.tvLastSync)
        last.text = if (st.lastResult.isBlank()) {
            "上次操作：还没有"
        } else {
            "上次操作：${formatTime(st.lastResultAt)} ${st.lastResult}"
        }
        val net = findViewById<TextView>(R.id.tvNetStatus)
        val sb = StringBuilder()
        if (syncing) sb.append("正在联网同步…")
        if (!syncing && st.lastNetError.isNotBlank()) {
            sb.append("上次联网同步失败：").append(com.bellnote.sync.SyncNetErrors.describe(st.lastNetError))
            if (st.lastNetErrorAt > 0) sb.append("（${formatTime(st.lastNetErrorAt)}）")
        }
        if (st.lastNetSuccessAt > 0) {
            if (sb.isNotEmpty()) sb.append('\n')
            sb.append("上次成功：").append(formatTime(st.lastNetSuccessAt)).append(' ').append(st.lastNetSummary)
        }
        if (sb.isEmpty()) sb.append("打开 App、保存或点「立即同步」时会自动联网同步。")
        net.text = sb.toString()
        val syncBtn = findViewById<Button>(R.id.btnSyncNow)
        syncBtn.isEnabled = !syncing
        syncBtn.alpha = if (syncing) 0.45f else 1f
        syncBtn.text = if (syncing) "正在同步…" else "立即同步"
        // 0 条冲突时不占位置；有冲突才出现提示 + 入口
        val conflict = findViewById<TextView>(R.id.tvConflictCount)
        val conflictButton = findViewById<Button>(R.id.btnConflicts)
        if (st.conflictCount > 0) {
            conflict.visibility = View.VISIBLE
            conflictButton.visibility = View.VISIBLE
            conflict.text = "有 ${st.conflictCount} 条冲突等你选（两份都留着，不会丢）"
            conflictButton.isEnabled = true
            conflictButton.alpha = 1f
        } else {
            conflict.visibility = View.GONE
            conflictButton.visibility = View.GONE
        }
        findViewById<TextView>(R.id.tvPairCode).text = pairCode
            ?: if (st.role == SyncRole.PENDING) "待分配：等域主分配角色后才能生成配对码" else "（配对码读取失败，请停用后新建同步空间）"
        val inviteOk = SyncAccessRules.canInvite(st.role) && pairCode != null
        findViewById<Button>(R.id.btnCopyCode).isEnabled = inviteOk
        findViewById<Button>(R.id.btnShareCode).isEnabled = inviteOk
        findViewById<Button>(R.id.btnCopyCode).alpha = if (inviteOk) 1f else 0.45f
        findViewById<Button>(R.id.btnShareCode).alpha = if (inviteOk) 1f else 0.45f

        val warnings = ArrayList<String>()
        if (st.skippedBootstrap > 0) {
            warnings.add(
                "有 ${st.skippedBootstrap} 条旧待办数据不合法（如标题为空 / 时长异常），没纳入同步。" +
                    "请回首页编辑修正或删除后，停用同步再重新新建 / 加入同步空间。"
            )
        }
        if (st.pendingCalendar > 0) {
            warnings.add(
                "有 ${st.pendingCalendar} 条待办的日历还没写成功（可能没日历权限或被系统拒绝）。" +
                    "账本已保存，打开 App / 对账时会自动重试。"
            )
        }
        if (st.calendarUnavailable) {
            warnings.add(
                "这次没能完整读取系统日历或参会人（可能没给日历权限，或被系统暂时拒绝）。" +
                    "为了不误删，本轮没有把任何读不到的事件当成被删除，也没有改动原件；恢复权限/下次同步会自动重试。"
            )
        }
        if (st.skippedSystemEvents > 0) {
            warnings.add(
                "有 ${st.skippedSystemEvents} 条系统日程因为标题/备注/地点/重复规则超长或格式不合法，这次跳过了（原样留在本机日历，没有截断也没有上传）。" +
                    "去日历里改短或删掉不需要的日程后，下次同步会重新检查。"
            )
        }
        if (st.pendingSystemEvents > 0) {
            warnings.add(
                "有 ${st.pendingSystemEvents} 条系统日程还没写进本机「同步日程」日历（可能没日历权限或被系统拒绝）。" +
                    "版本还在，打开 App / 下次同步会自动重试。"
            )
        }
        if (st.versionCount >= 45_000) {
            warnings.add(
                "同步版本快接近上限（${st.versionCount} / ${SyncLimits.MAX_VERSIONS}）：" +
                    "建议停用同步后新建同步空间来清掉旧版本历史（本机待办不会丢）。"
            )
        }
        if (st.leftDevices.isNotEmpty()) {
            if (st.role == SyncRole.OWNER) {
                warnings.add("有设备已退出（${st.leftDevices.size} 台）：点下面的「立即换锁」按新配对码重新配对；旧码随即作废。")
            } else {
                warnings.add("有设备已退出。若域主已换锁，请到「空间与设备设置」用域主的新配对码重新加入（本机数据保留）。")
            }
        }
        if (st.role != SyncRole.PENDING && st.epoch > 0 && st.lastNetError == "bad-key-or-tampered") {
            warnings.add("打不开最新同步内容：可能域主已换锁 —— 请到「空间与设备设置」用域主当面给的新配对码重新加入（本机数据保留）。")
        }
        val warning = findViewById<TextView>(R.id.tvSyncWarning)
        warning.visibility = if (warnings.isEmpty()) View.GONE else View.VISIBLE
        warning.text = warnings.joinToString("\n")
    }

    // ---------------- 立即同步（联网中转，手动入口） ----------------

    private fun startNetSync() {
        if (syncing) return
        if (status?.enabled != true) {
            toast("同步还没开启")
            return
        }
        syncing = true
        render()
        SyncOps.run {
            val result: SyncEngine.NetSyncResult? = try {
                engine.syncNow()
            } catch (e: Exception) {
                null
            }
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                syncing = false
                if (result == null) {
                    toast("同步失败：内部错误（本机数据没动）")
                } else if (result.ok) {
                    toast(
                        "同步完成：新增 ${result.added} / 修改 ${result.changed} / 删除 ${result.deleted} / 冲突 ${result.conflicts}" +
                            if (result.rejectedUnauthorized > 0) " · 按最新角色表拒绝越权版本 ${result.rejectedUnauthorized} 条" else ""
                    )
                } else {
                    toast("同步失败：" + com.bellnote.sync.SyncNetErrors.describe(result.error))
                }
                reloadOnBackground()
            }
        }
    }

    // ---------------- 新建 / 加入 ----------------

    private fun onCreateSpace() {
        if (busy) return
        val input = findViewById<EditText>(R.id.etServer).text.toString().ifBlank { NtfyEndpoint.DEFAULT }
        val check = NtfyEndpoint.check(input)
        if (!check.ok) {
            AlertDialog.Builder(this).setTitle("服务器地址不对")
                .setMessage(check.reason ?: "请检查服务器地址").setPositiveButton("知道了", null).show()
            return
        }
        promptText("给同步空间起个名字（1～${SyncSpaceName.MAX_LENGTH} 字）", "空间名", "我的空间", SyncSpaceName.MAX_LENGTH) { raw ->
            val valid = SyncSpaceName.valid(raw)
            if (valid == null) {
                toast("空间名要 1～${SyncSpaceName.MAX_LENGTH} 个字，不能为空或含控制字符")
                return@promptText
            }
            busy = true
            SyncOps.run {
                try {
                    // 新方式不再让用户二选一：Bellnote 待办和系统日历事项统一按每条勾选（默认不勾）。
                    engine.createSpace(check.normalized, SyncScope.ALL_CALENDAR, valid)
                    runOnUiThread {
                        busy = false
                        if (isFinishing || isDestroyed) return@runOnUiThread
                        reloadOnBackground { showCreatedDialog() }
                    }
                } catch (e: SyncFormatException) {
                    runOnUiThread {
                        busy = false
                        if (!isFinishing && !isDestroyed) toast("新建失败：" + SyncEngine.userMessage(e.code))
                    }
                } catch (e: Exception) {
                    runOnUiThread {
                        busy = false
                        if (!isFinishing && !isDestroyed) toast("新建失败：" + e.javaClass.simpleName)
                    }
                }
            }
        }
    }

    private fun showCreatedDialog() {
        AlertDialog.Builder(this)
            .setTitle("已新建同步空间")
            .setMessage(
                "空间名：${status?.spaceName ?: "我的空间"}。你是域主；之后只有域主能改空间名（1～20 字）。\n\n" +
                    "新规则：每条事项要在编辑页勾选「同步到其他设备」才会同步（新建默认不勾，不勾 = 仅本机）。" +
                    "勾上后可选发给全部设备或指定设备；创建者设备永远保留原件。\n\n" +
                    "配对码已经生成在本页，带上了空间名——它就是钥匙，只当面给信任的设备，不要发群里。\n\n" +
                    "下一步：另一台设备粘贴配对码「加入同步空间」，加入后先是「待分配」，你在设备列表里把它设为成员或管理者，" +
                    "它才开始收到「全部设备」的历史事项。两台都开着 App 时会经 ntfy 自动加密同步，也可以点「立即同步」。" +
                    "没网时仍可点「导出同步包」，对方加入后再导入这个包。"
            )
            .setPositiveButton("复制配对码") { _, _ -> copyCode() }
            .setNegativeButton("知道了", null)
            .show()
    }

    private fun showJoinDialog() {
        val input = EditText(this).apply {
            hint = "粘贴对方的配对码（BNSYNC1. 开头）"
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or
                InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            minLines = 3
        }
        val hint = TextView(this).apply {
            text = "加入会开启同一个同步空间。配对码里带着空间名（旧码显示「未命名空间」），点加入后会先显示空间名让你确认。\n\n" +
                "新加入先「待分配」：什么都看不到，等域主在设备列表里分配为成员或管理者后，才开始收到「全部设备」的历史事项；" +
                "每条事项默认不勾，旧码加入按老设备先当成员。加入不会动你现有的系统日历原件；" +
                "收到的是独立本机日历「同步日程」里的副本（含参会人的只读单向、不回写原账号、不发邀请）。\n\n" +
                "配对码就是钥匙：只当面给信任的设备，不要发群里。"
            textSize = 12f
            setPadding(0, 0, 0, dp(8))
        }
        val container = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(22), dp(8), dp(22), 0)
            addView(hint)
            addView(input)
        }
        val dialog = AlertDialog.Builder(this)
            .setTitle("加入同步空间")
            .setView(container)
            .setPositiveButton("加入", null)
            .setNegativeButton("取消", null)
            .create()
        dialog.show()
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            if (busy) return@setOnClickListener
            val raw = input.text.toString()
            // 加入前先解出空间名给用户看（新码带名字；旧码显示「未命名空间」），确认后才真正加入。
            val preview = try {
                PairCode.decode(raw)
            } catch (e: SyncFormatException) {
                toast("配对码不对：" + SyncEngine.userMessage(e.code))
                return@setOnClickListener
            }
            val shownName = preview.spaceName ?: SyncSpaceName.UNNAMED_LEGACY_JOIN
            AlertDialog.Builder(this)
                .setTitle("加入「$shownName」？")
                .setMessage(
                    "空间名：$shownName\n" +
                        (if (preview.spaceName == null) "这是旧配对码：加入后先按老设备处理（先当成员，等域主分配 / 确认）。\n" else "这是新配对码；加入后先是「待分配」，等域主在设备列表里把你设为成员或管理者。\n") +
                        "加入后本机已有事项默认都不勾（从零开始勾）；加入不会动你现有的系统日历原件。配对码就是钥匙，只当面给信任的设备。"
                )
                .setPositiveButton("加入") { _, _ ->
                    busy = true
                    SyncOps.run {
                        try {
                            engine.joinSpace(raw)
                            runOnUiThread {
                                busy = false
                                if (isFinishing || isDestroyed) return@runOnUiThread
                                dialog.dismiss()
                                reloadOnBackground { toast("已加入「$shownName」。打开 App / 保存后会自动联网同步，也可点「立即同步」或导入离线包") }
                            }
                        } catch (e: SyncFormatException) {
                            runOnUiThread {
                                busy = false
                                if (!isFinishing && !isDestroyed) toast("加入失败：" + SyncEngine.userMessage(e.code))
                            }
                        } catch (e: Exception) {
                            runOnUiThread {
                                busy = false
                                if (!isFinishing && !isDestroyed) toast("加入失败：" + e.javaClass.simpleName)
                            }
                        }
                    }
                }
                .setNegativeButton("取消", null)
                .show()
        }
    }

    // ---------------- 配对码 ----------------

    private fun copyCode() {
        val code = pairCode ?: return
        try {
            val clipboard = getSystemService(ClipboardManager::class.java)
            clipboard?.setPrimaryClip(ClipData.newPlainText("Bellnote 配对码", code))
            toast("配对码已复制。它就是钥匙：只当面给信任的设备，不要发群里")
        } catch (e: Exception) {
            toast("复制失败：" + e.javaClass.simpleName)
        }
    }

    private fun shareCode() {
        val code = pairCode ?: return
        try {
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(
                    Intent.EXTRA_TEXT,
                    "Bellnote 跨设备同步配对码（就是钥匙，只当面给信任的设备，不要发到群里；丢了就换新同步空间）：\n$code"
                )
            }
            startActivity(Intent.createChooser(send, "分享配对码"))
        } catch (e: Exception) {
            toast("分享失败：" + e.javaClass.simpleName)
        }
    }

    // ---------------- 导出 ----------------

    private fun onExportUri(uri: Uri?) {
        if (uri == null || busy) return
        busy = true
        SyncOps.run {
            var message: String
            var ok = false
            try {
                val result = engine.exportPackage()
                val stream = contentResolver.openOutputStream(uri, "wt")
                if (stream == null) {
                    message = "导出失败：文件打不开"
                } else {
                    stream.use { it.write(result.bytes) }
                    message = "已导出同步包：${result.versionCount} 个版本，${result.bytes.size} 字节"
                    ok = true
                }
            } catch (e: SyncFormatException) {
                message = "导出失败：" + SyncEngine.userMessage(e.code)
            } catch (e: Exception) {
                message = "导出失败：" + e.javaClass.simpleName
            }
            runOnUiThread {
                busy = false
                if (isFinishing || isDestroyed) return@runOnUiThread
                toast(message)
                if (ok) reloadOnBackground()
            }
        }
    }

    // ---------------- 导入 ----------------

    private fun onImportUri(uri: Uri) {
        if (busy) return
        busy = true
        SyncOps.run {
            try {
                val bytes = contentResolver.openInputStream(uri)?.use { readLimited(it) }
                    ?: throw SyncFormatException("truncated")
                val inspection = engine.inspectImport(bytes)
                runOnUiThread {
                    busy = false
                    if (!isFinishing && !isDestroyed) showImportPreview(inspection)
                }
            } catch (e: SyncFormatException) {
                runOnUiThread {
                    busy = false
                    if (!isFinishing && !isDestroyed) {
                        toast("导入失败：" + SyncEngine.userMessage(e.code) + "；本机数据没有改动")
                    }
                }
            } catch (e: Exception) {
                runOnUiThread {
                    busy = false
                    if (!isFinishing && !isDestroyed) {
                        toast("导入失败：" + e.javaClass.simpleName + "；本机数据没有改动")
                    }
                }
            }
        }
    }

    private fun readLimited(input: InputStream): ByteArray {
        val out = ByteArrayOutputStream()
        val buf = ByteArray(8192)
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            out.write(buf, 0, n)
            if (out.size() > SyncLimits.MAX_PACKAGE_BYTES) throw SyncFormatException("too-large")
        }
        return out.toByteArray()
    }

    private fun showImportPreview(inspection: SyncEngine.ImportInspection) {
        val d = inspection.plan.diff
        val message = StringBuilder()
            .append("新增 ${d.added} 条 / 修改 ${d.changed} 条 / 删除 ${d.deleted} 条 / 冲突 ${d.conflicts} 条\n")
            .apply {
                if (inspection.rejectedUnauthorized > 0) {
                    append("按合并后的最新角色表，有 ${inspection.rejectedUnauthorized} 条版本来自已降级/无权的设备，已拒绝（不会生效）。\n")
                }
                if (d.conflicts > 0) append("冲突的待办不会自动选一方，也不会丢任何一份；导入后在「处理冲突」里逐个选。\n")
                append("确认时还会再核对一次本机状态；如果预览之后本机又变了，会拒绝并请你重新预览。")
            }.toString()
        AlertDialog.Builder(this)
            .setTitle("导入前预览")
            .setMessage(message)
            .setPositiveButton("确认导入") { _, _ -> applyInspection(inspection) }
            .setNegativeButton("取消", null)
            .show()
    }

    private fun applyInspection(inspection: SyncEngine.ImportInspection) {
        if (busy) return
        busy = true
        SyncOps.run {
            try {
                val report = engine.applyImport(inspection)
                val d = report.diff
                val message = "已导入：新增 ${d.added} / 修改 ${d.changed} / 删除 ${d.deleted} / 冲突 ${d.conflicts}" +
                    if (report.calendarFailures > 0) {
                        "\n有 ${report.calendarFailures} 条待办的日历没写上（可能没日历权限）；" +
                            "账本已更新，打开 App / 对账时会自动重试。"
                    } else ""
                runOnUiThread {
                    busy = false
                    if (isFinishing || isDestroyed) return@runOnUiThread
                    toast(message)
                    reloadOnBackground()
                }
            } catch (e: SyncFormatException) {
                runOnUiThread {
                    busy = false
                    if (isFinishing || isDestroyed) return@runOnUiThread
                    if (e.code == "preview-stale") {
                        AlertDialog.Builder(this)
                            .setTitle("本机状态变过了")
                            .setMessage(
                                "预览之后这台手机又新增 / 修改 / 删除了待办，旧预览作废，这次没有导入（" +
                                    "你的新改动都还在）。请重新点「导入同步包」再预览确认。"
                            )
                            .setPositiveButton("知道了", null)
                            .show()
                        reloadOnBackground()
                    } else {
                        toast("导入失败：" + SyncEngine.userMessage(e.code) + "；这次没有改动本机账本")
                        reloadOnBackground()
                    }
                }
            } catch (e: Exception) {
                runOnUiThread {
                    busy = false
                    if (!isFinishing && !isDestroyed) {
                        toast("导入失败：" + e.javaClass.simpleName + "；请重新预览")
                        reloadOnBackground()
                    }
                }
            }
        }
    }

    // ---------------- 停用 ----------------

    private fun confirmDisable() {
        AlertDialog.Builder(this)
            .setTitle("停用跨设备同步？")
            .setMessage(
                "本机待办和日历不会动；之前收进「同步日程」日历的副本会留下，成为本机普通日程。\n" +
                    "所有事项的同步勾选都会清空为「不勾」，本机事项全保留；以后重新加入空间从零开始勾。\n" +
                    "会清掉这台手机上的同步配置、钥匙、同步版本、日历映射和冲突暂存。停用不算退出：设备仍在原空间名单里，域主以后可以移出。" +
                    "要换空间/要离开空间请用「退出这个空间」。"
            )
            .setPositiveButton("停用") { _, _ ->
                if (busy) return@setPositiveButton
                busy = true
                SyncOps.run {
                    try {
                        engine.disable()
                        runOnUiThread {
                            busy = false
                            if (isFinishing || isDestroyed) return@runOnUiThread
                            status = null
                            pairCode = null
                            render()
                            toast("已停用；本机待办和日历没动")
                            reloadOnBackground()
                        }
                    } catch (e: Exception) {
                        runOnUiThread {
                            busy = false
                            if (!isFinishing && !isDestroyed) toast("停用失败：" + e.javaClass.simpleName)
                        }
                    }
                }
            }
            .setNegativeButton("取消", null)
            .show()
    }

    // ---------------- 小工具 ----------------

    private fun formatTime(at: Long): String =
        SimpleDateFormat("MM-dd HH:mm", Locale.CHINA).format(Date(at))

    private fun stampForFile(): String =
        SimpleDateFormat("yyyyMMdd-HHmm", Locale.CHINA).format(Date())

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun toast(message: String) {
        Toast.makeText(this, message, Toast.LENGTH_LONG).show()
    }

    override fun onOptionsItemSelected(item: MenuItem): Boolean {
        if (handleHomeUp(item)) return true
        return super.onOptionsItemSelected(item)
    }
}
