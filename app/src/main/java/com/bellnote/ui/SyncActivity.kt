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
import android.widget.LinearLayout
import android.widget.RadioButton
import android.widget.TextView
import android.widget.Toast
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import com.bellnote.R
import com.bellnote.sync.SyncEngine
import com.bellnote.sync.SyncFormatException
import com.bellnote.sync.SyncLimits
import com.bellnote.sync.SyncOps
import com.bellnote.sync.SyncScope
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
        if (!st.enabled) return
        findViewById<TextView>(R.id.tvSyncScope).text = when (st.scope) {
            SyncScope.ALL_CALENDAR ->
                "同步范围：系统日历全部待办\n" +
                    "扫可写日历里「今天本地零点起还没结束」的日程（含全天、跨天、重复系列整条、地点、备注、原始重复规则）；" +
                    "不含只读节假日/生日订阅和多年以前已结束的历史。含参会人的账号日程只读单向：只收进本机独立日历「同步日程」的副本，" +
                    "不传参会人/组织者、不发邀请、绝不回写原账号；无参会人的才双向、并发冲突两份都留到冲突页选。\n" +
                    "改范围须先停用，再重新新建/加入。"
            SyncScope.BELLNOTE ->
                "同步范围：仅 Bellnote（只同步 Bellnote 自己的待办账本，行为同以前）。\n" +
                    "要改成「系统日历全部待办」须先停用，再重新新建/加入。"
        }
        findViewById<TextView>(R.id.tvSyncState).text = buildString {
            append("联网同步已开启 · 端到端加密，经 ntfy 专用主题中转")
            append("\n空间号：").append(st.spaceId.take(8)).append("…")
            append("\n服务器：").append(st.server)
            append("\n同步版本：").append(st.versionCount).append(" 个")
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
        if (sb.isEmpty()) sb.append("联网同步已开启：打开 App / 本地保存后会自动同步，也可以点「立即同步」。")
        sb.append("\n只在你触发时经 ntfy 短期中转端到端加密的账本快照；不是云端长期备份。")
        net.text = sb.toString()
        val syncBtn = findViewById<Button>(R.id.btnSyncNow)
        syncBtn.isEnabled = !syncing
        syncBtn.alpha = if (syncing) 0.45f else 1f
        syncBtn.text = if (syncing) "正在同步…" else "立即同步"
        val conflict = findViewById<TextView>(R.id.tvConflictCount)
        conflict.text = if (st.conflictCount > 0) {
            "冲突待处理：${st.conflictCount} 条（未选之前不猜，也不丢任何一份）"
        } else {
            "冲突待处理：0 条"
        }
        val conflictButton = findViewById<Button>(R.id.btnConflicts)
        conflictButton.isEnabled = st.conflictCount > 0
        conflictButton.alpha = if (st.conflictCount > 0) 1f else 0.45f
        findViewById<TextView>(R.id.tvPairCode).text =
            pairCode ?: "（配对码读取失败，请停用后新建同步空间）"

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
                        "同步完成：新增 ${result.added} / 修改 ${result.changed} / 删除 ${result.deleted} / 冲突 ${result.conflicts}"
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
        val scope = if (findViewById<RadioButton>(R.id.rbScopeCalendar).isChecked) {
            SyncScope.ALL_CALENDAR
        } else {
            SyncScope.BELLNOTE
        }
        busy = true
        SyncOps.run {
            try {
                engine.createSpace(check.normalized, scope)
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

    private fun showCreatedDialog() {
        AlertDialog.Builder(this)
            .setTitle("已新建同步空间")
            .setMessage(
                "同步范围：${status?.scope?.label ?: SyncScope.BELLNOTE.label}（配对码里带着范围，加入的设备会跟着用；要改范围须先停用再新建/加入）。\n\n" +
                    "配对码已经生成在本页——它就是钥匙，只当面给信任的设备，不要发群里。\n\n" +
                    "下一步：另一台设备粘贴配对码「加入同步空间」。两台都开着 App 时会经 ntfy 自动加密同步，" +
                    "也可以点「立即同步」。没网时仍可点「导出同步包」，用系统文件管理器或分享面板传给另一台，" +
                    "对方加入后再导入这个包。\n\n" +
                    "选了「系统日历全部待办」的话：本机可写日历里今天起未结束的日程会开始纳入；如果还没给日历权限，先回首页授权。"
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
            text = "加入会开启同一个同步空间。同步范围自动跟随对方的配对码：旧码 = 仅 Bellnote；带范围的码会显示在同步页顶部，" +
                "加入后不能直接改（要换先停用再重新加入）。\n\n" +
                "加入不会动你现有的系统日历原件；之后打开 App / 保存后会自动经 ntfy 加密同步，也可点「立即同步」；" +
                "没网时导入对方导出的同步包也能传。本机已有的「同标题 + 同开始时间」同类型记录会按同一件事合并。" +
                "若对方范围含系统日历：收到的是独立本机日历「同步日程」里的副本（含参会人的只读单向、不回写原账号、不发邀请）。\n\n" +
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
            busy = true
            SyncOps.run {
                try {
                    engine.joinSpace(raw)
                    runOnUiThread {
                        busy = false
                        if (isFinishing || isDestroyed) return@runOnUiThread
                        dialog.dismiss()
                        reloadOnBackground { toast("已加入同步空间。打开 App / 保存后会自动联网同步，也可点「立即同步」或导入离线包") }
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
                    "会清掉这台手机上的同步配置、钥匙、同步版本、日历映射和冲突暂存；以后要同步得新建同步空间或重新加入。" +
                    "要换同步范围也是先停用，再重新新建/加入。"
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
