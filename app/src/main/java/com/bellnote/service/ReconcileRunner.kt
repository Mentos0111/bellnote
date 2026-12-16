package com.bellnote.service

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import com.bellnote.App
import com.bellnote.R
import com.bellnote.data.Prefs
import com.bellnote.data.ReconcileReport
import com.bellnote.data.Reconciler
import com.bellnote.data.TodoStore
import com.bellnote.ui.ReconcileActivity
import com.bellnote.util.Permissions

/** 跑一次对账 + 记下时间 + 有差异时发通知。定时任务和手动按钮共用。 */
object ReconcileRunner {

    private const val TAG = "ReconcileRunner"
    private const val NOTIFY_ID = 1002

    /** 标记删除超过 90 天的账本行物理清掉。 */
    private const val PRUNE_AFTER_MS = 90L * 24 * 60 * 60 * 1000

    fun check(context: Context, notify: Boolean = false): ReconcileReport {
        val app = context.applicationContext
        // H4/M3：对账前先把同步的账本 / 日历待重试队列补齐（同步没开时是空操作）
        try {
            com.bellnote.sync.SyncEngine(app).recoverAll()
        } catch (e: Exception) {
            Log.w(TAG, "同步恢复失败：${e.javaClass.simpleName}")
        }
        val report = Reconciler.run(app)
        Prefs.setLastReconcileAt(app, report.checkedAt)
        Prefs.setLastReconcileSummary(app, report.summary())
        // 顺手清掉三个月前标记删除的账本行
        TodoStore(app).pruneDeleted(PRUNE_AFTER_MS)
        if (!report.consistent && notify) notifyDiff(app, report)
        return report
    }

    private fun notifyDiff(context: Context, report: ReconcileReport) {
        if (!Permissions.hasPostNotifications(context)) return
        val intent = Intent(context, ReconcileActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        val pending = PendingIntent.getActivity(
            context,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val lines = report.diffs.take(5).joinToString("\n") { diff ->
            "〔${diff.kind.badge}〕${diff.title}　${diff.detail}"
        }
        val body = buildString {
            append("清单 ${report.localCount} 条 · 日历 ${report.calendarCount} 条")
            append("\n")
            append(lines)
            val rest = report.diffs.size - 5
            if (rest > 0) append("\n…还有 $rest 条，点开看全部")
            append("\n点这里去补齐或清理")
        }
        val notification = NotificationCompat.Builder(context, App.CHANNEL_EVENTS)
            .setSmallIcon(R.drawable.ic_launcher)
            .setContentTitle("日历和待办清单对不上：${report.summary()}")
            .setContentText(report.summary())
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setContentIntent(pending)
            .build()
        try {
            NotificationManagerCompat.from(context).notify(NOTIFY_ID, notification)
        } catch (e: Exception) {
            Log.w(TAG, "发对账通知失败", e)
        }
    }
}
