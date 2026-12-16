package com.bellnote.sync

import android.util.Log
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.locks.ReentrantLock

/**
 * 进程内唯一的一把「同步写账门闩」（H4 / M4）。
 *
 * TodoStore 的所有本地写入口（新建 / 编辑 / 删除 / 对账 / 基线导入）与同步的
 * 预览 / 应用 / resolve / materialize / 恢复 全部包在 [withLock] 里（可重入）：
 *  - 本机写入不会在「读预览状态 → 写版本表 → 落账本」中间插队；
 *  - 同一时间只有一个同步操作在跑；
 *  - 配合同一个 SQLite 事务，一起成功或一起回滚。
 */
object SyncGate {
    @PublishedApi
    internal val lock = ReentrantLock()

    /** inline：允许被包住的函数里直接 return（非局部返回），也保持可重入。 */
    inline fun <T> withLock(block: () -> T): T {
        lock.lock()
        try {
            return block()
        } finally {
            lock.unlock()
        }
    }
}

/**
 * 同步重活（数据库 / 日历 / 加密）的单一后台执行器（M4）：不在主线程跑，也天然串行。
 * 回调由各页面自己 post 回主线程更新 UI。
 */
object SyncOps {
    private val executor: ExecutorService = Executors.newSingleThreadExecutor { r ->
        Thread(r, "bellnote-sync").apply { isDaemon = true }
    }

    fun run(task: () -> Unit): Future<*> = executor.submit {
        try {
            task()
        } catch (t: Throwable) {
            Log.w("SyncOps", "sync task failed: " + t.javaClass.simpleName)
        }
    }
}
