package com.bellnote.ui

import android.app.Activity
import android.app.Application
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.LayoutInflater
import android.view.ViewGroup
import android.widget.ProgressBar
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AlertDialog
import androidx.core.content.FileProvider
import androidx.core.content.pm.PackageInfoCompat
import com.bellnote.R
import com.bellnote.net.UpdateApk
import com.bellnote.net.UpdateChecker
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.lang.ref.WeakReference
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 应用内下载更新：点更新弹窗的「去下载」后由 App 自己拉 APK、显示进度、校验，再交给系统安装器。
 *
 * 安卓不允许静默装包：没授权「安装未知应用」先去系统设置；授权回来自动继续；
 * 安装界面由系统弹出，用户还要自己点「安装」。这两步是系统要求，这里不绕过。
 *
 * 文件只写 App 私有目录 filesDir/updates/，经 FileProvider 交给系统；不需要存储权限。
 * 状态（running / progressUi / pendingPermission）只在主线程读写；下载在单线程 executor。
 */
object ApkUpdater {

    private const val CONNECT_TIMEOUT_MS = 10_000
    private const val READ_TIMEOUT_MS = 15_000
    private const val BUFFER_SIZE = 16 * 1024
    private const val PROGRESS_STEP_BYTES = 128L * 1024
    private const val PROGRESS_STEP_NANOS = 120_000_000L
    private const val MAX_APK_BYTES = 300L * 1024 * 1024
    private const val MIME_APK = "application/vnd.android.package-archive"

    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    private var running: DownloadJob? = null
    private var progressUi: ProgressUi? = null
    private var pendingPermission: PendingPermission? = null

    private class DownloadJob(
        val activityRef: WeakReference<Activity>,
        val appContext: Context,
        val info: UpdateChecker.Info,
        val file: File,
        val part: File,
    ) {
        val cancelled = AtomicBoolean(false)
        var watcherApp: Application? = null
        var watcher: Application.ActivityLifecycleCallbacks? = null
    }

    private class ProgressUi(
        val job: DownloadJob,
        val dialog: AlertDialog,
        val bar: ProgressBar,
        val status: TextView,
    )

    private class PendingPermission(
        val activityRef: WeakReference<Activity>,
        val info: UpdateChecker.Info,
        val app: Application,
        val callbacks: Application.ActivityLifecycleCallbacks,
    )

    private enum class FinishResult { SUCCESS, VERIFY_FAILED, DOWNLOAD_FAILED }

    private enum class Verification { VALID, INVALID, MISSING }

    private abstract class ActivityWatcher : Application.ActivityLifecycleCallbacks {
        override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {}
        override fun onActivityStarted(activity: Activity) {}
        override fun onActivityResumed(activity: Activity) {}
        override fun onActivityPaused(activity: Activity) {}
        override fun onActivityStopped(activity: Activity) {}
        override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
    }

    /** 更新弹窗里点「去下载」的入口（主线程）。已下好且校验过的包直接复用，不再下载。 */
    fun start(activity: Activity, info: UpdateChecker.Info) {
        if (activity.isFinishing || activity.isDestroyed) return
        clearPendingPermission()
        if (running != null) {
            toast(activity, R.string.apk_update_already_running)
            return
        }
        val appContext = activity.applicationContext
        val dir = File(appContext.filesDir, "updates")
        val file = File(dir, UpdateApk.apkFileName(info.versionName))
        val job = DownloadJob(
            activityRef = WeakReference(activity),
            appContext = appContext,
            info = info,
            file = file,
            part = File(dir, "${file.name}.part"),
        )
        running = job
        registerDestroyWatcher(job)
        // 已有旧包时先静默校验，能用就直接复用；没有才马上摆出进度框。
        if (!file.isFile && !showProgressFor(job)) return
        io.execute { downloadOrReuse(job) }
    }

    // ---------- 后台：校验缓存 / 流式下载 / 校验新包 ----------

    private fun downloadOrReuse(job: DownloadJob) {
        var connection: HttpURLConnection? = null
        try {
            if (job.cancelled.get()) return
            // 1. 上次下好的包：仍然通过三项校验就复用，否则删掉重下。
            if (job.file.isFile) {
                if (verifyApk(job) == Verification.VALID) {
                    postFinish(job, FinishResult.SUCCESS)
                    return
                }
                job.file.delete()
            }
            // 2. 流式下载到 .part，成功后再改名。
            job.file.parentFile?.mkdirs()
            job.part.delete()
            postToMain { if (running === job) showProgressFor(job) }
            val url = UpdateApk.downloadUrl(job.info.downloadUrl)
            connection = (URL(url).openConnection() as HttpURLConnection).apply {
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                requestMethod = "GET"
                instanceFollowRedirects = true // 跟随 Gitee 的跳转
                setRequestProperty("User-Agent", "Bellnote/" + UpdateChecker.currentVersionName(job.appContext))
                setRequestProperty("Accept", "$MIME_APK, */*")
            }
            val response = connection.responseCode
            if (response != HttpURLConnection.HTTP_OK) throw IOException("HTTP $response")
            if (!"https".equals(connection.url.protocol, ignoreCase = true)) throw IOException("not https")
            val total = connection.contentLengthLong.takeIf { it > 0L } ?: -1L
            if (total > MAX_APK_BYTES) throw IOException("too large")

            var downloaded = 0L
            var lastReportedBytes = 0L
            var lastReportedAt = 0L
            connection.inputStream.use { input ->
                FileOutputStream(job.part).use { output ->
                    val buffer = ByteArray(BUFFER_SIZE)
                    while (true) {
                        if (job.cancelled.get()) return
                        val count = input.read(buffer)
                        if (count < 0) break
                        output.write(buffer, 0, count)
                        downloaded += count
                        if (downloaded > MAX_APK_BYTES) throw IOException("too large")
                        val now = System.nanoTime()
                        if (downloaded - lastReportedBytes >= PROGRESS_STEP_BYTES ||
                            now - lastReportedAt >= PROGRESS_STEP_NANOS
                        ) {
                            lastReportedBytes = downloaded
                            lastReportedAt = now
                            postProgress(job, downloaded, total)
                        }
                    }
                    output.flush()
                    output.fd.sync()
                }
            }
            if (job.cancelled.get()) return
            postProgress(job, downloaded, total)

            // 3. 改名成正式文件，再校验三项；不过就删掉，绝不交给安装器。
            job.file.delete()
            if (!job.part.renameTo(job.file)) throw IOException("rename failed")
            if (job.cancelled.get()) {
                job.file.delete()
                return
            }
            if (verifyApk(job) == Verification.VALID) {
                postFinish(job, FinishResult.SUCCESS)
            } else {
                job.file.delete()
                postFinish(job, FinishResult.VERIFY_FAILED)
            }
        } catch (e: Exception) {
            job.part.delete()
            if (job.cancelled.get()) return
            job.file.delete()
            postFinish(job, FinishResult.DOWNLOAD_FAILED)
        } finally {
            job.part.delete()
            runCatching { connection?.disconnect() }
        }
    }

    // ---------- 安装前校验：包名 / versionCode / 签名 ----------

    private fun verifyApk(job: DownloadJob): Verification = runCatching {
        if (!job.file.isFile) return Verification.MISSING
        val pm = job.appContext.packageManager
        val flags = signatureFlags()
        val archive = pm.getPackageArchiveInfo(job.file.absolutePath, flags)
            ?: return Verification.INVALID
        val current = pm.getPackageInfo(job.appContext.packageName, flags)
        val failure = UpdateApk.verify(
            expectedPackage = job.appContext.packageName,
            expectedVersionCode = job.info.versionCode,
            actualPackage = archive.packageName,
            actualVersionCode = PackageInfoCompat.getLongVersionCode(archive).toInt(),
            currentSignatures = signaturesOf(current),
            downloadedSignatures = signaturesOf(archive),
        )
        if (failure == null) Verification.VALID else Verification.INVALID
    }.getOrDefault(Verification.INVALID)

    private fun signatureFlags(): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            @Suppress("DEPRECATION")
            PackageManager.GET_SIGNATURES
        }

    /** API 28+ 用 SigningInfo，26-27 用旧 signatures；统一转成 SHA-256 集合再比较。 */
    @Suppress("DEPRECATION")
    private fun signaturesOf(info: PackageInfo): Set<String> {
        val raw: List<ByteArray> = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val signing = info.signingInfo
            if (signing == null) {
                emptyList()
            } else {
                val signers =
                    if (signing.hasMultipleSigners()) signing.apkContentsSigners
                    else signing.signingCertificateHistory
                signers?.map { it.toByteArray() }.orEmpty()
            }
        } else {
            info.signatures?.map { it.toByteArray() }.orEmpty()
        }
        return raw.map { sha256(it) }.toSet()
    }

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString("") { String.format("%02x", it.toInt() and 0xFF) }

    // ---------- 主线程：进度框 / 授权 / 拉起系统安装 ----------

    private fun showProgressFor(job: DownloadJob): Boolean {
        if (progressUi?.job === job) return true
        val activity = job.activityRef.get()
        if (activity == null || activity.isFinishing || activity.isDestroyed) {
            requestCancel(job, notifyUser = false)
            return false
        }
        val view = LayoutInflater.from(activity).inflate(R.layout.dialog_update_progress, null)
        val bar = view.findViewById<ProgressBar>(R.id.pbUpdateProgress)
        val status = view.findViewById<TextView>(R.id.tvUpdateProgressStatus)
        view.findViewById<TextView>(R.id.tvUpdateProgressTitle).text =
            activity.getString(R.string.apk_update_download_title)
        status.text = activity.getString(R.string.apk_update_progress_prepare)
        bar.isIndeterminate = false
        bar.progress = 0
        val dialog = AlertDialog.Builder(activity).setView(view).setCancelable(false).create()
        dialog.setCanceledOnTouchOutside(false)
        dialog.window?.setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
        dialog.setOnShowListener {
            val metrics = activity.resources.displayMetrics
            dialog.window?.setLayout(
                (metrics.widthPixels * 0.86f).toInt(),
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        view.findViewById<TextView>(R.id.btnUpdateProgressCancel).setOnClickListener {
            requestCancel(job, notifyUser = true)
        }
        progressUi = ProgressUi(job, dialog, bar, status)
        return try {
            dialog.show()
            true
        } catch (e: Exception) {
            if (progressUi?.job === job) progressUi = null
            requestCancel(job, notifyUser = false)
            false
        }
    }

    private fun updateProgress(job: DownloadJob, downloaded: Long, total: Long) {
        val ui = progressUi ?: return
        if (ui.job !== job) return
        val known = total > 0L
        ui.bar.isIndeterminate = !known
        if (known) ui.bar.progress = UpdateApk.progressPercent(downloaded, total)
        ui.status.text = UpdateApk.progressText(downloaded, total)
    }

    private fun requestCancel(job: DownloadJob, notifyUser: Boolean) {
        job.cancelled.set(true)
        unregisterDestroyWatcher(job)
        if (running === job) running = null
        val ui = progressUi
        if (ui?.job === job) {
            progressUi = null
            dismissQuietly(ui.dialog)
        }
        if (notifyUser) {
            val activity = job.activityRef.get()
            if (activity != null && !activity.isFinishing && !activity.isDestroyed) {
                toast(activity, R.string.apk_update_cancelled)
            }
        }
    }

    private fun finishOnMain(job: DownloadJob, result: FinishResult) {
        if (running !== job) return // 已经取消 / 被新任务替换，旧结果不再碰界面
        running = null
        unregisterDestroyWatcher(job)
        val ui = progressUi
        if (ui?.job === job) {
            progressUi = null
            dismissQuietly(ui.dialog)
        }
        val activity = job.activityRef.get()
        if (activity == null || activity.isFinishing || activity.isDestroyed) return
        when (result) {
            FinishResult.SUCCESS -> {
                if (canRequestInstall(activity)) installApk(activity, job.file)
                else showPermissionPrompt(activity, job.info)
            }
            FinishResult.VERIFY_FAILED -> showMessage(activity, R.string.apk_update_verify_failed)
            FinishResult.DOWNLOAD_FAILED -> showMessage(activity, R.string.apk_update_download_failed)
        }
    }

    private fun showPermissionPrompt(activity: Activity, info: UpdateChecker.Info) {
        if (activity.isFinishing || activity.isDestroyed) return
        val dialog = AlertDialog.Builder(activity)
            .setTitle(R.string.apk_update_permission_title)
            .setMessage(R.string.apk_update_permission_message)
            .setPositiveButton(R.string.apk_update_go_settings) { _, _ -> openInstallSettings(activity, info) }
            .setNegativeButton(R.string.apk_update_cancel, null)
            .create()
        runCatching { dialog.show() }
    }

    private fun openInstallSettings(activity: Activity, info: UpdateChecker.Info) {
        if (activity.isFinishing || activity.isDestroyed) return
        watchForPermission(activity, info)
        val intent = Intent(
            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
            Uri.parse("package:${activity.packageName}"),
        )
        runCatching { activity.startActivity(intent) }.onFailure {
            clearPendingPermission()
            toast(activity, R.string.apk_update_settings_failed)
        }
    }

    /** 去系统设置前登记：回来一 resume，有权限就继续走「复用已下好的包 → 安装」。 */
    private fun watchForPermission(activity: Activity, info: UpdateChecker.Info) {
        clearPendingPermission()
        val app = activity.application
        val watcher = object : ActivityWatcher() {
            override fun onActivityResumed(a: Activity) {
                val pending = pendingPermission ?: return
                if (a !== pending.activityRef.get()) return
                if (canRequestInstall(a)) {
                    clearPendingPermission()
                    start(a, pending.info)
                } else {
                    toast(a, R.string.apk_update_permission_still_needed)
                }
            }

            override fun onActivityDestroyed(a: Activity) {
                val pending = pendingPermission ?: return
                if (a === pending.activityRef.get()) clearPendingPermission()
            }
        }
        pendingPermission = PendingPermission(WeakReference(activity), info, app, watcher)
        app.registerActivityLifecycleCallbacks(watcher)
    }

    private fun clearPendingPermission() {
        val pending = pendingPermission ?: return
        pendingPermission = null
        runCatching { pending.app.unregisterActivityLifecycleCallbacks(pending.callbacks) }
    }

    private fun installApk(activity: Activity, file: File) {
        if (activity.isFinishing || activity.isDestroyed) return
        if (!file.isFile) {
            toast(activity, R.string.apk_update_file_missing)
            return
        }
        val uri = runCatching {
            FileProvider.getUriForFile(activity, "${activity.packageName}.fileprovider", file)
        }.getOrNull()
        if (uri == null) {
            toast(activity, R.string.apk_update_install_failed)
            return
        }
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, MIME_APK)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            clipData = ClipData.newRawUri("Bellnote update", uri)
        }
        runCatching { activity.startActivity(intent) }
            .onFailure { toast(activity, R.string.apk_update_install_failed) }
    }

    private fun canRequestInstall(activity: Activity): Boolean =
        runCatching { activity.packageManager.canRequestPackageInstalls() }.getOrDefault(false)

    private fun showMessage(activity: Activity, messageRes: Int) {
        if (activity.isFinishing || activity.isDestroyed) return
        runCatching {
            AlertDialog.Builder(activity)
                .setTitle(R.string.apk_update_failed_title)
                .setMessage(messageRes)
                .setPositiveButton(R.string.apk_update_ok, null)
                .show()
        }
    }

    // ---------- 生命周期小工具 ----------

    /** 下载期间盯着当前 Activity：它被销毁/重建就取消并清掉 .part，别让状态卡在「下载中」。 */
    private fun registerDestroyWatcher(job: DownloadJob) {
        val app = job.activityRef.get()?.application ?: return
        val watcher = object : ActivityWatcher() {
            override fun onActivityDestroyed(activity: Activity) {
                if (activity === job.activityRef.get()) requestCancel(job, notifyUser = false)
            }
        }
        job.watcherApp = app
        job.watcher = watcher
        app.registerActivityLifecycleCallbacks(watcher)
    }

    private fun unregisterDestroyWatcher(job: DownloadJob) {
        val app = job.watcherApp ?: return
        val watcher = job.watcher ?: return
        job.watcherApp = null
        job.watcher = null
        runCatching { app.unregisterActivityLifecycleCallbacks(watcher) }
    }

    private fun toast(activity: Activity, messageRes: Int) {
        if (activity.isFinishing || activity.isDestroyed) return
        runCatching { Toast.makeText(activity, messageRes, Toast.LENGTH_SHORT).show() }
    }

    private fun dismissQuietly(dialog: AlertDialog) {
        runCatching { if (dialog.isShowing) dialog.dismiss() }
    }

    private fun postToMain(block: () -> Unit) {
        main.post(block)
    }

    private fun postProgress(job: DownloadJob, downloaded: Long, total: Long) {
        postToMain { updateProgress(job, downloaded, total) }
    }

    private fun postFinish(job: DownloadJob, result: FinishResult) {
        postToMain { finishOnMain(job, result) }
    }
}
