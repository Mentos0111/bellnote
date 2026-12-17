/**
 * 自动同步调度器（鸿蒙等价 Android 3.22.0 SyncAutoSync）：
 *  - requestAutoSync() 只排队：DEBOUNCE_MS 内多次触发合并成一次（写成功一批里不会连发多次）；
 *  - 单飞 + 并回一轮：正在同步时又来的请求只记 rerun，本轮结束后再跑一轮；
 *  - 真正的同步动作由 SyncEngine 在模块加载时注册的 runner 执行（engine.syncNow()，自己拿 SYNC_GATE 并串行），
 *    本模块不 import SyncEngine/TodoOps，避免循环依赖；
 *  - 失败静默：syncNow 会把失败码写进 net_last_error 偏好，不 toast；下次打开同步页可见；
 *  - 不产生回声：同步落账走 TodoOps *Core（不经过会 request 的公开包装），syncNow 本身不请求自动同步。
 */
import { common } from '@kit.AbilityKit';

export type AutoSyncRunner = (ctx: common.UIAbilityContext) => Promise<boolean>;

const DEBOUNCE_MS = 1500;

let ctxRef: common.UIAbilityContext | null = null;
let runner: AutoSyncRunner | null = null;
let timer: number = -1;
let running: boolean = false;
let rerun: boolean = false;

/** 同步把新数据落进账本/日历后的界面刷新通知（Index 注册：它只重读日历，不再触发自动同步）。 */
let appliedListener: (() => void) | null = null;

/** Index 注册/替换（单监听）：自动同步有变化、手动立即同步/导入/冲突选用成功后调它刷新首页 todos。 */
export function setSyncAppliedListener(fn: (() => void) | null): void {
  appliedListener = fn;
}

/** 通知界面重读待办列表（只读日历、不写、不 requestAutoSync → 不会循环触发同步）。 */
export function notifySyncApplied(): void {
  if (appliedListener !== null) {
    try {
      appliedListener();
    } catch (e) {
      // 界面刷新失败不影响同步本身
    }
  }
}

/** 注记一个可用的 UIAbilityContext（Index 入口/前台时调用）。 */
export function setAutoSyncContext(ctx: common.UIAbilityContext): void {
  ctxRef = ctx;
}

/** SyncEngine 模块加载时注册真正的同步执行器。 */
export function registerAutoSyncRunner(fn: AutoSyncRunner): void {
  runner = fn;
}

/** 请求一次（防抖后的）自动同步；未开启同步由 runner 自己在开头判断并直接返回。 */
export function requestAutoSync(): void {
  if (ctxRef === null || runner === null) {
    return;
  }
  if (running) {
    rerun = true;
    return;
  }
  if (timer >= 0) {
    return;
  }
  timer = setTimeout(() => {
    timer = -1;
    runAutoSync();
  }, DEBOUNCE_MS);
}

async function runAutoSync(): Promise<void> {
  if (running || ctxRef === null || runner === null) {
    return;
  }
  running = true;
  let anyChanged = false;
  try {
    do {
      rerun = false;
      const c = ctxRef;
      const fn = runner;
      if (c === null || fn === null) {
        break;
      }
      try {
        const changed = await fn(c);
        if (changed === true) {
          anyChanged = true;
        }
      } catch (e) {
        // 自动同步失败静默（状态已由 syncNow 写进 prefs：net_last_error / net_last_error_at），不弹 toast
      }
    } while (rerun);
  } finally {
    running = false;
  }
  if (anyChanged) {
    // 自动同步成功且有变化 → 让首页/列表从日历重读（Round 44：回前台时 loadTodos 先跑、sync 后完成，之前不重绘）
    notifySyncApplied();
  }
  if (rerun) {
    requestAutoSync();
  }
}
