package com.bellnote.ui

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.IntentCompat
import com.bellnote.data.MANUAL_DEFAULT_DURATION_MINUTES
import com.bellnote.data.TodoSpec
import com.bellnote.parser.QuickParse
import com.bellnote.util.ChatZipText

/**
 * 「分享一段文字给 Bellnote」「选中文字 → Bellnote 记一条」「把聊天记录包分享过来」的落点。
 *
 * 没有界面：收到文字就地用本地规则解析（明天下午三点交作业），
 * 能认出时间就直接把编辑页填好给你看一眼；认不出就只填标题、让你点时间。
 *
 * 微信 / QQ 的「转发 → 选择手机中的应用」递的是一个 .zip（里面是「聊天记录.txt」），
 * 所以这里除了文字，还要能把包里的文字抠出来，见 [ChatZipText]。
 */
class QuickAddActivity : AppCompatActivity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val text = incomingText()
        if (text.isBlank()) {
            if (sharedFileUris().isNotEmpty()) {
                Toast.makeText(this, "没从这个文件里读到文字", Toast.LENGTH_SHORT).show()
            }
            finish()
            return
        }
        val now = System.currentTimeMillis()
        val parsed = QuickParse.parseFirstLine(text, now)
        val intent = if (parsed != null) {
            Toast.makeText(
                this,
                "已认出：${parsed.title}",
                Toast.LENGTH_SHORT
            ).show()
            EditActivity.intentForSpec(
                this,
                TodoSpec(parsed.title, parsed.startMillis, parsed.durationMinutes)
            )
        } else {
            EditActivity.intentForSpec(
                this,
                TodoSpec(
                    title = firstLine(text).take(40),
                    startMillis = alignedNextHour(),
                    durationMinutes = MANUAL_DEFAULT_DURATION_MINUTES
                )
            )
        }
        startActivity(intent)
        finish()
    }

    private fun incomingText(): String {
        val fromSend = intent?.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString().orEmpty()
        if (fromSend.isNotBlank()) return fromSend.trim()
        // 「选中文字 → 处理文字」给的是 EXTRA_PROCESS_TEXT
        val fromProcess = intent?.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString().orEmpty()
        if (fromProcess.isNotBlank()) return fromProcess.trim()
        return sharedFileText()
    }

    /** 微信 / QQ 递过来的聊天记录包：解开、读包里的文字。多个包时取第一个读得出文字的。 */
    private fun sharedFileText(): String {
        for (uri in sharedFileUris()) {
            val text = readArchive(uri)
            if (text.isNotBlank()) return text
        }
        return ""
    }

    private fun readArchive(uri: Uri): String = try {
        contentResolver.openInputStream(uri)?.use { ChatZipText.read(it) }.orEmpty()
    } catch (e: Exception) {
        ""
    }

    /**
     * 微信「转发 → 选择手机中的应用」发的是 SEND_MULTIPLE（多个文件），
     * 普通 App 发的是 SEND（单个）；两种都收，优先拿单个的那个。
     */
    private fun sharedFileUris(): List<Uri> {
        val uris = ArrayList<Uri>()
        IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)?.let(uris::add)
        IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)
            ?.let(uris::addAll)
        val clip = intent?.clipData
        if (clip != null) {
            for (index in 0 until clip.itemCount) {
                clip.getItemAt(index).uri?.let(uris::add)
            }
        }
        return uris.distinct()
    }

    private fun firstLine(text: String): String =
        text.lines().firstOrNull { it.isNotBlank() }?.trim().orEmpty()

    /** 认不出时间时给个「下一个整点」，用户在编辑页调一下就行。 */
    private fun alignedNextHour(): Long {
        val calendar = java.util.Calendar.getInstance()
        calendar.add(java.util.Calendar.HOUR_OF_DAY, 1)
        calendar.set(java.util.Calendar.MINUTE, 0)
        calendar.set(java.util.Calendar.SECOND, 0)
        calendar.set(java.util.Calendar.MILLISECOND, 0)
        return calendar.timeInMillis
    }
}
