/**
 * 跨进程「写 / 对账临界区」互斥（独立审查 B2 返工）：
 *  - UI 进程里会写账本/日历/同步数据的入口（SyncEngine 公开方法、TodoOps 公开写入口、
 *    ReconcileEngine 的四个 apply* 与 runReconcile）除本进程 SYNC_GATE 外，还要拿同一把文件锁
 *    app_write.lock（ctx.filesDir 下，fcntl 非阻塞 tryLock）；
 *  - WorkScheduler 后台对账进程与 UI 进程的 SYNC_GATE 不共享，靠这把文件锁挡住：后台只 tryLock，
 *    拿不到返回 busy 跳过本轮，不读半套状态、不写 last_*、不发通知；
 *  - ntfy 补查仍用 ntfy_catchup.lock（网络轮询整个过程一直持有）；对账在拿 app_write.lock 后再
 *    非阻塞 tryLock 一次 ntfy_catchup.lock，补查写账本/日历期间不读。补查内部经 TodoOps 公共入口
 *    写账本/日历时也会拿 app_write.lock（每次写一遍，不会长时间占着）；
 *  - 锁顺序固定：SYNC_GATE（本进程）→ app_write.lock →（仅对账）ntfy_catchup.lock 非阻塞。
 *    没有任何地方持 ntfy_catchup.lock 去阻塞等 app_write.lock：补查拿 app_write 时若对账正持有，
 *    对账的 ntfy tryLock 拿不到会立刻释放 app_write 并返回 busy，补查随后可继续，不形成环；
 *  - UI 写入口拿不到时最多短暂重试（默认 5 秒），仍拿不到抛 AppWriteLockBusyError（调用方如实失败）；
 *    后台/手动对账用 tryAcquireReconcileLocks 非阻塞返回 null → error='busy'；
 *  - 持锁期间只能调 *Core/内部函数，不能再调会取锁的公开入口（SYNC_GATE 不可重入）。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { SYNC_GATE } from './SyncGate';

export const APP_WRITE_LOCK_FILE: string = '/app_write.lock';
export const NTFY_CATCHUP_LOCK_FILE: string = '/ntfy_catchup.lock';
export const APP_WRITE_LOCK_BUSY: string = 'busy';

export class AppWriteLockBusyError extends Error {
  constructor() {
    super(APP_WRITE_LOCK_BUSY);
    this.name = 'AppWriteLockBusyError';
  }
}

function openTryLock(ctx: common.UIAbilityContext, name: string): fs.File | null {
  let f: fs.File | null = null;
  try {
    f = fs.openSync(ctx.filesDir + name, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
    f.tryLock(true);
    return f;
  } catch (e) {
    if (f !== null) {
      try {
        fs.closeSync(f);
      } catch (e2) {
        // ignore
      }
    }
    return null;
  }
}

function releaseFiles(files: fs.File[] | null): void {
  if (files === null) {
    return;
  }
  for (let i = 0; i < files.length; i++) {
    try {
      files[i].unlock();
    } catch (e) {
      // ignore
    }
    try {
      fs.closeSync(files[i]);
    } catch (e2) {
      // ignore
    }
  }
}

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(() => {
      resolve();
    }, ms);
  });
}

/** 只取文件锁（非阻塞）：app_write.lock，可选再取 ntfy_catchup.lock；任一拿不到就全放掉返回 null。 */
export function tryLockAppWriteFiles(ctx: common.UIAbilityContext, alsoNtfy: boolean = false): fs.File[] | null {
  const files: fs.File[] = [];
  const first = openTryLock(ctx, APP_WRITE_LOCK_FILE);
  if (first === null) {
    return null;
  }
  files.push(first);
  if (alsoNtfy) {
    const second = openTryLock(ctx, NTFY_CATCHUP_LOCK_FILE);
    if (second === null) {
      releaseFiles(files);
      return null;
    }
    files.push(second);
  }
  return files;
}

/** 释放 tryLockAppWriteFiles 拿到的文件锁。 */
export function releaseAppWriteFiles(files: fs.File[] | null): void {
  releaseFiles(files);
}

/**
 * 同步 / 本地写 / 修复入口用：先拿本进程 SYNC_GATE，再拿 app_write.lock（最多等 waitMs 毫秒，短暂重试）。
 * 返回释放函数（内部先放文件锁再放 SYNC_GATE）；超时抛 AppWriteLockBusyError，调用方必须如实失败。
 */
export async function acquireAppWrite(ctx: common.UIAbilityContext,
  waitMs: number = 5000): Promise<() => void> {
  const gateRelease = await SYNC_GATE.acquire();
  const deadline = Date.now() + waitMs;
  while (true) {
    const files = tryLockAppWriteFiles(ctx, false);
    if (files !== null) {
      return () => {
        releaseFiles(files);
        gateRelease();
      };
    }
    if (Date.now() >= deadline) {
      break;
    }
    await sleep(60);
  }
  gateRelease();
  throw new AppWriteLockBusyError();
}

/**
 * 对账（手动/后台/修复）用：先拿 SYNC_GATE，再非阻塞 tryLock app_write.lock + ntfy_catchup.lock。
 * 拿不到返回 null（调用方按 busy 处理：不读、不写 last_*、不发通知、不修复）。返回释放函数。
 */
export async function tryAcquireReconcileLocks(ctx: common.UIAbilityContext): Promise<(() => void) | null> {
  const gateRelease = await SYNC_GATE.acquire();
  const files = tryLockAppWriteFiles(ctx, true);
  if (files === null) {
    gateRelease();
    return null;
  }
  return () => {
    releaseFiles(files);
    gateRelease();
  };
}
