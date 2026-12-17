/**
 * 跨设备同步 / 本地写的共用异步互斥闸门（FIFO）。
 * SyncEngine 的同步/导入/导出/停用、TodoOps 的 add/update/delete/recoverPending、ReconcileEngine 的 4 个 apply
 * 全部走同一个 SYNC_GATE：
 *  - 同步（含联网）期间，本地写会排队等同步结束（不会与 materialize 撞车把刚保存的内容覆盖）；
 *  - Reconcile 的整批修复期间，同步要等它结束；
 *  - 停用排在所有在途操作之后，停用后排队操作只会看到「未开启」。
 * 注意：闸门不可重入 —— 持有闸门的代码只能调 *Core / *Locked 内部函数，不能再调会 acquire 的公开入口。
 */
export class AsyncMutex {
  private tail: Promise<void> = Promise.resolve();

  async acquire(): Promise<() => void> {
    let release: () => void = () => {
    };
    const next: Promise<void> = new Promise<void>((resolve: () => void) => {
      release = resolve;
    });
    const prev = this.tail;
    this.tail = prev.then(() => next);
    await prev;
    return () => {
      release();
    };
  }
}

export const SYNC_GATE: AsyncMutex = new AsyncMutex();
