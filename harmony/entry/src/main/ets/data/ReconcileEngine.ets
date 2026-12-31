/**
 * 对账引擎 —— 对齐 Android 3.22.0 ReconcileRunner.check + Reconciler.run / applyMissing / applyExtra /
 * applyChanged / applyRemoved 的真实行为：
 *   1) 读本应用管理的日历事件：own ∪ 账本里活跃 eventId 对应的已纳入项（loadManagedCalendarTodos；
 *      读失败 → error='calendar' 或 'ledger'，绝不当作「日历没有」；对齐 Android 58a5757 的 queryManagedEvents）；
 *   1b) 先把上一轮没写完的「日历成功、账本没成功」pending 按 identifier 收尾；收不完就整轮报错（error='pending'），
 *       绝不拿旧账本去算「多 / 已删」并启用修复；
 *   2) 读本地账本（Preferences todo_ledger；读失败/结构不对 → error='ledger'）；
 *   3) 首次对账（reconcile_baseline_done=false；读失败是第三态 → error='baseline'）：把日历里现有的本应用待办收进账本当基线；
 *   4) 纯比对（compare）→ report；写 reconcile_last_at / reconcile_last_summary（同 Android Prefs 键名）。
 * 修复动作全部手动触发、只针对传入的差异列表；每一步都走 TodoOps 的 pending 可恢复写入并落盘，
 * 下一轮重新读日历/账本重新报告。部分失败会如实返回 done/failed 条数。
 * 鸿蒙未做跨设备同步 → pendingSyncIds 恒为空集；未做定时对账/差异通知（原生版尚无对应引擎）。
 * 已知对齐差异（如实记录）：compare 与 Android Reconciler 一样只比 标题/开始时间/时长/重复，不比 note。
 */
import { common } from '@kit.AbilityKit';
import { loadManagedCalendarTodos } from './CalendarStore';
import {
  activeLedgerEventIds, baselineDone, LEDGER_BASELINE_KEY, loadLedger, saveLedger, saveLastReconcile, setBaselineDone
} from './TodoLedger';
import {
  addTodoWithLedgerCore, deleteTodoWithLedgerCore, recoverPendingTodoOps, TodoOpResult, updateTodoWithLedgerCore
} from './TodoOps';
import { SYNC_GATE } from '../sync/SyncGate';
import { syncBlockCodeForLedgerId } from '../sync/SyncGuard';
import {
  compare, DIFF_CHANGED, DIFF_EXTRA, DIFF_MISSING, DIFF_REMOVED, DiffItem, LedgerEntry,
  ledgerFromCalendar, ReconcileReport
} from '../model/ReconcileModel';
import { hilog } from '@kit.PerformanceAnalysisKit';

const LOG_DOMAIN = 0x0001;
const LOG_TAG = 'BellnoteReconcile';

export { LEDGER_BASELINE_KEY };

/** 一次对账（含首次基线导入）的结果；ok=false 时 error 说明原因：calendar / ledger / pending / baseline。 */
export class ReconcileRunResult {
  ok: boolean = false;
  error: string = '';
  report: ReconcileReport | null = null;

  constructor(ok: boolean, error: string, report: ReconcileReport | null) {
    this.ok = ok;
    this.error = error;
    this.report = report;
  }
}

/** 一次修复的结果：成功几条 / 失败几条（部分失败也要说清楚，不能只报成功数）。 */
export class RepairResult {
  done: number = 0;
  failed: number = 0;
  error: string = '';

  constructor(done: number, failed: number, error: string) {
    this.done = done;
    this.failed = failed;
    this.error = error;
  }
}

function nextLedgerId(list: LedgerEntry[]): number {
  let max = 0;
  for (let i = 0; i < list.length; i++) {
    if (list[i].id > max) {
      max = list[i].id;
    }
  }
  return max + 1;
}

/** 跑一次完整对账（读日历 → 收尾 pending → 读账本 → 首次基线导入 → 比对 → 记上次对账时间/摘要）。 */
export async function runReconcile(ctx: common.UIAbilityContext): Promise<ReconcileRunResult> {
  // 对账的「日历侧」= managed（own ∪ 已纳入），不是全部可访问日历（对齐 Android queryManagedEvents）
  const ids = await activeLedgerEventIds(ctx);
  if (ids === null) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'runReconcile ledger read failed (event ids)');
    return new ReconcileRunResult(false, 'ledger', null);
  }
  const cal = await loadManagedCalendarTodos(ctx, ids);
  if (!cal.ok) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'runReconcile calendar read failed');
    return new ReconcileRunResult(false, 'calendar', null);
  }
  // 上一轮「日历写成功、账本没写成功」的 pending 必须先收尾；收不完就整轮报错，不算差异、不启用修复。
  const rec = await recoverPendingTodoOps(ctx);
  if (!rec.ok || rec.remaining > 0) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'runReconcile pending not settled remaining=%{public}d', rec.remaining);
    return new ReconcileRunResult(false, 'pending', null);
  }
  let calItems = cal.items;
  if (rec.recovered > 0) {
    // 收尾可能改动了日历（清重复旧事件）/ 至少改动了账本：重新读一遍日历再比
    const idsAgain = await activeLedgerEventIds(ctx);
    if (idsAgain === null) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'runReconcile ledger reread failed (event ids)');
      return new ReconcileRunResult(false, 'ledger', null);
    }
    const again = await loadManagedCalendarTodos(ctx, idsAgain);
    if (!again.ok) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'runReconcile calendar reread failed');
      return new ReconcileRunResult(false, 'calendar', null);
    }
    calItems = again.items;
  }
  const ledger = await loadLedger(ctx);
  if (ledger === null) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'runReconcile ledger read failed');
    return new ReconcileRunResult(false, 'ledger', null);
  }

  // 首次对账：把日历里现有的本应用待办收进账本当基线（已按 eventId 在账本里的不重复导）
  let imported = 0;
  const done = await baselineDone(ctx);
  if (done === null) {
    // 三态：读失败不能当「没做过首次对账」去重新导基线
    hilog.error(LOG_DOMAIN, LOG_TAG, 'runReconcile baseline flag read failed');
    return new ReconcileRunResult(false, 'baseline', null);
  }
  if (!done) {
    const now = Date.now();
    for (let i = 0; i < calItems.length; i++) {
      const item = calItems[i];
      let found = false;
      for (let j = 0; j < ledger.length; j++) {
        if (ledger[j].eventId === item.id) {
          found = true;
          break;
        }
      }
      if (found) {
        continue;
      }
      ledger.push(ledgerFromCalendar(item, 'baseline', nextLedgerId(ledger), now));
      imported++;
    }
    if (imported > 0) {
      if (!(await saveLedger(ctx, ledger))) {
        return new ReconcileRunResult(false, 'ledger', null);
      }
    }
    if (!(await setBaselineDone(ctx, true))) {
      return new ReconcileRunResult(false, 'ledger', null);
    }
    hilog.info(LOG_DOMAIN, LOG_TAG, 'baseline imported=%{public}d', imported);
  }

  const diffs = compare(ledger, calItems);
  const checkedAt = Date.now();
  const report = new ReconcileReport(ledger.length, calItems.length, diffs, imported, checkedAt);
  await saveLastReconcile(ctx, checkedAt, report.summary());
  hilog.info(LOG_DOMAIN, LOG_TAG, 'reconcile local=%{public}d calendar=%{public}d diffs=%{public}d imported=%{public}d',
    report.localCount, report.calendarCount, report.diffs.length, report.baselineImported);
  return new ReconcileRunResult(true, '', report);
}

function noteOpFailure(r: TodoOpResult, fallback: string): string {
  if (r.error === 'ledger' || r.error === 'pending') {
    return 'ledger';
  }
  return fallback;
}

/**
 * 补齐缺失：把清单里有、日历里没有的（kind=MISSING）写回日历；写成功一条就把新 eventId 回写账本。
 * 走 TodoOps pending（账本写失败会留 pending 阻止下一轮对账启修复，不再只 hilog）。
 */
async function applyMissingCore(ctx: common.UIAbilityContext, diffs: DiffItem[]): Promise<RepairResult> {
  let done = 0;
  let failed = 0;
  let error = '';
  for (let i = 0; i < diffs.length; i++) {
    const diff = diffs[i];
    if (diff.kind !== DIFF_MISSING || diff.local === null) {
      continue;
    }
    const local = diff.local;
    const blockM = await syncBlockCodeForLedgerId(ctx, local.id);
    if (blockM.length > 0) {
      // 同步冲突未决：不补、不写日历/账本；整批返回 conflict-pending 给页面提示
      failed++;
      if (error.length === 0) {
        error = 'conflict-pending';
      }
      continue;
    }
    const r = await addTodoWithLedgerCore(ctx, local.toTodoItem(), '', 'reconcile', local.id);
    if (r.ok) {
      done++;
    } else {
      failed++;
      if (error.length === 0) {
        error = noteOpFailure(r, r.error);
      }
      hilog.error(LOG_DOMAIN, LOG_TAG, 'applyMissing failed localId=%{public}d err=%{public}s', local.id, r.error);
    }
  }
  hilog.info(LOG_DOMAIN, LOG_TAG, 'applyMissing done=%{public}d failed=%{public}d', done, failed);
  return new RepairResult(done, failed, error);
}

/**
 * 清理多余：删掉日历里有、本地清单里没有的（kind=EXTRA，全部是本应用写进去的事件）。
 * 每条走 deleteTodoWithLedger（日历删成功、账本没删成功也留 pending 并计失败）。
 */
async function applyExtraCore(ctx: common.UIAbilityContext, diffs: DiffItem[]): Promise<RepairResult> {
  let done = 0;
  let failed = 0;
  let error = '';
  for (let i = 0; i < diffs.length; i++) {
    const diff = diffs[i];
    if (diff.kind !== DIFF_EXTRA || diff.calendar === null) {
      continue;
    }
    const r = await deleteTodoWithLedgerCore(ctx, diff.calendar.id, false);
    if (r.ok) {
      done++;
    } else {
      failed++;
      if (error.length === 0) {
        error = noteOpFailure(r, r.error);
      }
      hilog.error(LOG_DOMAIN, LOG_TAG, 'applyExtra failed err=%{public}s', r.error);
    }
  }
  hilog.info(LOG_DOMAIN, LOG_TAG, 'applyExtra done=%{public}d failed=%{public}d', done, failed);
  return new RepairResult(done, failed, error);
}

/**
 * 修正不一致：以本地清单为准，把日历里对不上的那条改回账本内容（时间/时长/重复/标题），
 * 改成功一条就把（可能重建后的新）eventId 回写账本。走 TodoOps pending。
 */
async function applyChangedCore(ctx: common.UIAbilityContext, diffs: DiffItem[]): Promise<RepairResult> {
  let done = 0;
  let failed = 0;
  let error = '';
  for (let i = 0; i < diffs.length; i++) {
    const diff = diffs[i];
    if (diff.kind !== DIFF_CHANGED || diff.local === null || diff.calendar === null) {
      continue;
    }
    const local = diff.local;
    const r = await updateTodoWithLedgerCore(ctx, diff.calendar.id, local.toTodoItem(), '', 'reconcile', local.id);
    if (r.ok) {
      done++;
    } else {
      failed++;
      if (error.length === 0) {
        error = noteOpFailure(r, r.error);
      }
      hilog.error(LOG_DOMAIN, LOG_TAG, 'applyChanged failed localId=%{public}d err=%{public}s', local.id, r.error);
    }
  }
  hilog.info(LOG_DOMAIN, LOG_TAG, 'applyChanged done=%{public}d failed=%{public}d', done, failed);
  return new RepairResult(done, failed, error);
}

/**
 * 清掉已删：之前写进过日历、现在日历里已经被删的条目（kind=REMOVED）从本地清单移除。
 * 只改本地账本（日历里本来就没有了）；返回成功/失败条数。
 */
async function applyRemovedCore(ctx: common.UIAbilityContext, diffs: DiffItem[]): Promise<RepairResult> {
  const removeIds: number[] = [];
  let skipped = 0;
  let error = '';
  for (let i = 0; i < diffs.length; i++) {
    const diff = diffs[i];
    if (diff.kind === DIFF_REMOVED && diff.local !== null) {
      const blockR = await syncBlockCodeForLedgerId(ctx, diff.local.id);
      if (blockR.length > 0) {
        // 同步冲突未决：不从账本删这条（否则本地删了却进不了版本）
        skipped++;
        if (error.length === 0) {
          error = 'conflict-pending';
        }
        continue;
      }
      removeIds.push(diff.local.id);
    }
  }
  if (removeIds.length === 0) {
    return new RepairResult(0, skipped, error);
  }
  const ledger = await loadLedger(ctx);
  if (ledger === null) {
    return new RepairResult(0, removeIds.length, 'ledger');
  }
  const rest: LedgerEntry[] = [];
  let removed = 0;
  for (let i = 0; i < ledger.length; i++) {
    if (removeIds.indexOf(ledger[i].id) >= 0) {
      removed++;
    } else {
      rest.push(ledger[i]);
    }
  }
  if (!(await saveLedger(ctx, rest))) {
    return new RepairResult(0, removeIds.length, 'ledger');
  }
  hilog.info(LOG_DOMAIN, LOG_TAG, 'applyRemoved done=%{public}d failed=%{public}d', removed,
    removeIds.length - removed + skipped);
  return new RepairResult(removed, removeIds.length - removed + skipped, error);
}

// ---------------- 对外的 4 个修复入口：整批持同一把 SYNC_GATE（内部调 *Core，不重入 acquire） ----------------

export async function applyMissing(ctx: common.UIAbilityContext, diffs: DiffItem[]): Promise<RepairResult> {
  const release = await SYNC_GATE.acquire();
  try {
    return await applyMissingCore(ctx, diffs);
  } finally {
    release();
  }
}

export async function applyExtra(ctx: common.UIAbilityContext, diffs: DiffItem[]): Promise<RepairResult> {
  const release = await SYNC_GATE.acquire();
  try {
    return await applyExtraCore(ctx, diffs);
  } finally {
    release();
  }
}

export async function applyChanged(ctx: common.UIAbilityContext, diffs: DiffItem[]): Promise<RepairResult> {
  const release = await SYNC_GATE.acquire();
  try {
    return await applyChangedCore(ctx, diffs);
  } finally {
    release();
  }
}

export async function applyRemoved(ctx: common.UIAbilityContext, diffs: DiffItem[]): Promise<RepairResult> {
  const release = await SYNC_GATE.acquire();
  try {
    return await applyRemovedCore(ctx, diffs);
  } finally {
    release();
  }
}
