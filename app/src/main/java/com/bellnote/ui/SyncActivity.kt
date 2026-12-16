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
import android.widget.TextView
import android.widget.Toast
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import com.bellnote.R
import com.bellnote.sync.SyncEngine
import com.bellnote.sync.SyncFormatException
import com.bellnote.sync.SyncLimits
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
 * 跨设备同步页（本卡：共同底座 + 离线同步包；不联网）。
 * 沿用设置页的主题/按钮/字体/间距，不改首页视觉。
 */
class SyncActivity : AppCompatActivity() {

    private lateinit var engine: SyncEngine
    private var busy = false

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
    }

    override fun onResume() {
        super.onResume()
        render()
        // 幂等自愈：上次导入如果中途被打断（版本表换了、账本没落完），这里补齐。
        Thread {
            try {
                engine.materializeAll()
            } catch (e: Exception) {
                // 只忽略：下次再打开或下次导入仍会重试
            }
            runOnUiThread { if (!isFinishing && !isDestroyed) render() }
        }.start()
    }

    private fun render() {
        val st = engine.status()
        findViewById<View>(R.id.groupDisabled).visibility = if (st.enabled) View.GONE else View.VISIBLE
        findViewById<View>(R.id.groupEnabled).visibility = if (st.enabled) View.VISIBLE else View.GONE
        if (!st.enabled) return
        findViewById<TextView>(R.id.tvSyncState).text = buildString {
            append("已开启 · 只在本机保存配置，本版不联网（ntfy 联网在下一版）")
            append("\n空间号：").append(st.spaceId.take(8)).append("…")
            append("\n服务器：").append(st.server)
            append("\n同步版本：").append(st.versionCount).append(" 个")
        }
        val last = findViewById<TextView>(R.id.tvLastSync)
        last.text = if (st.lastResult.isBlank()) {
            "上次同步：还没有（本卡只支持手动导入 / 导出离线包）"
        } else {
            "上次同步：${formatTime(st.lastResultAt)} ${st.lastResult}"
        }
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
            engine.pairCode() ?: "（配对码读取失败，请停用后新建同步空间）"
    }

    // ---------------- 新建 / 加入 ----------------

    private fun onCreateSpace() {
        val input = findViewById<EditText>(R.id.etServer).text.toString().ifBlank { NtfyEndpoint.DEFAULT }
        val check = NtfyEndpoint.check(input)
        if (!check.ok) {
            AlertDialog.Builder(this).setTitle("服务器地址不对")
                .setMessage(check.reason ?: "请检查服务器地址").setPositiveButton("知道了", null).show()
            return
        }
        try {
            engine.createSpace(check.normalized)
        } catch (e: SyncFormatException) {
            toast("新建失败：" + SyncEngine.userMessage(e.code))
            return
        } catch (e: Exception) {
            toast("新建失败：" + e.javaClass.simpleName)
            return
        }
        render()
        AlertDialog.Builder(this)
            .setTitle("已新建同步空间（离线，未联网）")
            .setMessage(
                "配对码已经生成在本页——它就是钥匙，只当面给信任的设备，不要发群里。\n\n" +
                    "下一步：点「导出同步包」，用系统文件管理器或分享面板传给另一台设备；" +
                    "对方粘贴配对码「加入同步空间」后再导入这个包。"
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
            text = "加入会把本机配置换成对方的空间（本机待办和日历先不动）。" +
                "之后导入对方导出的同步包；本机已有的「同标题 + 同开始时间」待办会按同一件事合并。\n\n" +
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
            try {
                engine.joinSpace(input.text.toString())
                dialog.dismiss()
                render()
                toast("已加入同步空间（离线）。下一步：导入对方导出的同步包")
            } catch (e: SyncFormatException) {
                toast("加入失败：" + SyncEngine.userMessage(e.code))
            } catch (e: Exception) {
                toast("加入失败：" + e.javaClass.simpleName)
            }
        }
    }

    // ---------------- 配对码 ----------------

    private fun copyCode() {
        val code = engine.pairCode() ?: return
        try {
            val clipboard = getSystemService(ClipboardManager::class.java)
            clipboard?.setPrimaryClip(ClipData.newPlainText("Bellnote 配对码", code))
            toast("配对码已复制。它就是钥匙：只当面给信任的设备，不要发群里")
        } catch (e: Exception) {
            toast("复制失败：" + e.javaClass.simpleName)
        }
    }

    private fun shareCode() {
        val code = engine.pairCode() ?: return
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
        Thread {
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
                toast(message)
                if (ok) render()
            }
        }.start()
    }

    // ---------------- 导入 ----------------

    private fun onImportUri(uri: Uri) {
        if (busy) return
        busy = true
        Thread {
            try {
                val bytes = contentResolver.openInputStream(uri)?.use { readLimited(it) }
                    ?: throw SyncFormatException("truncated")
                val inspection = engine.inspectImport(bytes)
                runOnUiThread {
                    busy = false
                    showImportPreview(inspection)
                }
            } catch (e: SyncFormatException) {
                runOnUiThread {
                    busy = false
                    toast("导入失败：" + SyncEngine.userMessage(e.code) + "；本机数据没有改动")
                }
            } catch (e: Exception) {
                runOnUiThread {
                    busy = false
                    toast("导入失败：" + e.javaClass.simpleName + "；本机数据没有改动")
                }
            }
        }.start()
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
                append("确认后才会写入本机账本和日历；取消就什么都不动。")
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
        Thread {
            try {
                val report = engine.applyImport(inspection)
                val d = report.diff
                val message = "已导入：新增 ${d.added} / 修改 ${d.changed} / 删除 ${d.deleted} / 冲突 ${d.conflicts}" +
                    if (report.calendarFailures > 0) {
                        "\n日历有 ${report.calendarFailures} 条没写上（可能没有日历权限）；账本已更新，授权后定时对账会补上。"
                    } else ""
                runOnUiThread {
                    busy = false
                    toast(message)
                    render()
                }
            } catch (e: Exception) {
                runOnUiThread {
                    busy = false
                    toast("导入失败：" + e.javaClass.simpleName + "；本机数据没有改动")
                    render()
                }
            }
        }.start()
    }

    // ---------------- 停用 ----------------

    private fun confirmDisable() {
        AlertDialog.Builder(this)
            .setTitle("停用跨设备同步？")
            .setMessage(
                "本机待办和日历不会动。\n" +
                    "会清掉这台手机上的同步配置、钥匙、同步版本和冲突暂存；以后要同步得新建同步空间或重新加入。"
            )
            .setPositiveButton("停用") { _, _ ->
                try {
                    engine.disable()
                    busy = false
                    render()
                    toast("已停用；本机待办和日历没动")
                } catch (e: Exception) {
                    toast("停用失败：" + e.javaClass.simpleName)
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
