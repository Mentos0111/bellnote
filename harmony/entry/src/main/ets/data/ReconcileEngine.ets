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
 * 鸿蒙未做跨设备同步 → pendingSyncIds 恒为空集。定时对账/差异通知已接：后台（WorkScheduler）调
 * runReconcile(ctx, true) 的只读模式（只读日历/账本 + 比对 + 写 last_*，不写日历/账本、不调 apply*），
 * 由 reconcile/ReconcileWorkAbility + ReconcileNotify 负责开关/权限/差异门槛与通知点击路由。
 * 已知对齐差异（如实记录）：compare 与 Android Reconciler 一样只比 标题/开始时间/时长/重复，不比 note；
 * 另比 allDay（仅当账本行明确写过 allDay；旧账本缺列先按日历事件回填，后台只读对账只回填内存不落盘）。
 */
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { calendarPendingStatus, loadManagedCalendarTodos } from './CalendarStore';
import {
  activeLedgerEventIds, baselineDone, LEDGER_BASELINE_KEY, loadLedger, saveLedger, saveLastReconcile, setBaselineDone
} from './TodoLedger';
import {
  addTodoWithLedgerCore, deleteTodoWithLedgerCore, pendingTodoOpsStatus, recoverPendingTodoOpsCore, TodoOpResult,
  updateTodoWithLedgerCore
} from './TodoOps';
import { acquireAppWrite, tryAcquireReconcileLocks } from '../sync/AppWriteLock';
import { requestAutoSync } from '../sync/SyncAuto';
import { syncBlockCodeForLedgerId } from '../sync/SyncGuard';
import {
  backfillAllDayFromCalendar, compare, DIFF_CHANGED, DIFF_EXTRA, DIFF_MISSING, DIFF_REMOVED, DiffItem, LedgerEntry,
  ledgerFromCalendar, ReconcileReport, repairAllDayForCalendar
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

/** 一次「同一临界区内的重新对账 + 修复」结果：runOk/error/report 是对账结果，hasTargets/repair 是该类差异的修复。 */
export class ReconcileRepairOutcome {
  runOk: boolean = false;
  error: string = '';
  report: ReconcileReport | null = null;
  hasTargets: boolean = false;
  repair: RepairResult | null = null;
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

/**
 * 跑一次完整对账。
 * 默认（手动，background=false）与旧行为一致：读日历 → 收尾 pending → 读账本 → 首次基线导入 → 比对 → 记 last_*。
 * 后台只读模式（background=true）：只读日历/账本 + 比对 + 写 last_*；不写日历、不写账本、不调 apply*；
 *   - 先只读检查 todo pending 与日历重建 pending：读不出或未收尾 → error='pending'（整轮放弃，不当作一致）；
 *   - 首次基线未建（建基线要写账本）→ error='baseline'（整轮放弃，等前台/手动对账建好基线）；
 *   - 日历读取跳过对账收尾（不删旧事件），见 loadManagedCalendarTodos(..., skipPendingSettle=true)。
 * 互斥（B2 返工）：与 SyncEngine 同步/导入、TodoOps 公共写入口、四个 apply* 共用 sync/AppWriteLock 的
 *   同一把跨进程文件锁 app_write.lock（本进程 SYNC_GATE 先拿，再非阻塞 tryLock app_write.lock 与
 *   ntfy_catchup.lock）；拿不到 → error='busy'，不读不写不发通知。持锁期间只调 *Core/只读函数，避免重入死锁。
 */
export async function runReconcile(ctx: common.UIAbilityContext,
  background: boolean = false): Promise<ReconcileRunResult> {
  if (background) {
    // WorkScheduler 进程可能复用旧 preferences 缓存：开跑前丢掉，重新从磁盘读设置/账本
    try {
      await preferences.removePreferencesFromCache(ctx, { name: 'bellnote_harmony' });
    } catch (e0) {
      // ignore
    }
  }
  const release = await tryAcquireReconcileLocks(ctx);
  if (release === null) {
    hilog.info(LOG_DOMAIN, LOG_TAG, 'runReconcile busy (app_write lock held by another writer)');
    return new ReconcileRunResult(false, 'busy', null);
  }
  try {
    return await runReconcileLocked(ctx, background);
  } finally {
    release();
  }
}

async function runReconcileLocked(ctx: common.UIAbilityContext,
  background: boolean): Promise<ReconcileRunResult> {
  if (background) {
    // 只读模式：pending 只能看不能收尾；有未收尾或读不出来 → 整轮放弃（不改日历/账本、不发通知）
    const pendOps = await pendingTodoOpsStatus(ctx);
    if (!pendOps.ok || pendOps.count > 0) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'runReconcile pending todo ops not settled ok=%{public}s count=%{public}d',
        pendOps.ok ? 'true' : 'false', pendOps.count);
      return new ReconcileRunResult(false, 'pending', null);
    }
    const pendCal = await calendarPendingStatus(ctx);
    if (!pendCal.ok || pendCal.count > 0) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'runReconcile calendar pending not settled ok=%{public}s count=%{public}d',
        pendCal.ok ? 'true' : 'false', pendCal.count);
      return new ReconcileRunResult(false, 'pending', null);
    }
  }
  // 对账的「日历侧」= managed（own ∪ 已纳入），不是全部可访问日历（对齐 Android queryManagedEvents）
  const ids = await activeLedgerEventIds(ctx);
  if (ids === null) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'runReconcile ledger read failed (event ids)');
    return new ReconcileRunResult(false, 'ledger', null);
  }
  const cal = await loadManagedCalendarTodos(ctx, ids, background);
  if (!cal.ok) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'runReconcile calendar read failed');
    return new ReconcileRunResult(false, 'calendar', null);
  }
  // 上一轮「日历写成功、账本没写成功」的 pending 必须先收尾；收不完就整轮报错，不算差异、不启用修复。
  // 后台只读模式不在这里收尾（前面已只读检查并 fail-closed），只调 *Core，避免 SYNC_GATE 重入。
  let calItems = cal.items;
  if (!background) {
    const rec = await recoverPendingTodoOpsCore(ctx);
    if (!rec.ok || rec.remaining > 0) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'runReconcile pending not settled remaining=%{public}d', rec.remaining);
      return new ReconcileRunResult(false, 'pending', null);
    }
    if (rec.recovered > 0) {
      requestAutoSync();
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
    if (background) {
      // 后台绝不写账本：首次基线还没建好就本轮放弃（等前台/手动对账建好基线），不当作一致、不发通知
      hilog.info(LOG_DOMAIN, LOG_TAG, 'runReconcile background skips baseline import (read-only)');
      return new ReconcileRunResult(false, 'baseline', null);
    }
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

  // 旧账本缺 allDay 的行：按 eventId 对应的日历事件 isAllDay 真值回填（不按标题猜；找不到/读不到保持未知不改写）。
  // 后台只读对账只在内存里用回填后的口径比对，绝不写账本；前台对账才持久化，保存失败按账本失败整轮返回。
  const allDayResolved = backfillAllDayFromCalendar(ledger, calItems);
  if (allDayResolved > 0 && !background) {
    if (!(await saveLedger(ctx, ledger))) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'runReconcile ledger save failed after allDay backfill');
      return new ReconcileRunResult(false, 'ledger', null);
    }
  }
  if (allDayResolved > 0) {
    hilog.info(LOG_DOMAIN, LOG_TAG, 'runReconcile allDay backfilled=%{public}d persisted=%{public}s',
      allDayResolved, background ? 'false' : 'true');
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
    if (!local.allDayKnown) {
      // 旧账本没写 allDay、又没有可配对的日历事件：拿不准，不能按定时新建（会把全天建成定时）。
      failed++;
      if (error.length === 0) {
        error = 'allday-unknown';
      }
      hilog.error(LOG_DOMAIN, LOG_TAG, 'applyMissing skipped localId=%{public}d err=allDay unknown', local.id);
      continue;
    }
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
    // 管理全部可访问日历（3.22.4）：own 事件现在可能在本应用任何一本日历里，按全部可访问日历删。
    const r = await deleteTodoWithLedgerCore(ctx, diff.calendar.id, true);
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
    if (!local.allDayKnown) {
      // 账本全天属性未知：不拿它当 false 写回日历/账本，保守跳过（等下次回填成功再修）。
      failed++;
      if (error.length === 0) {
        error = 'allday-unknown';
      }
      hilog.error(LOG_DOMAIN, LOG_TAG, 'applyChanged skipped localId=%{public}d err=allDay unknown', local.id);
      continue;
    }
    const item = local.toTodoItem();
    // 全天只升不降：账本明确全天 → 修成全天；日历已是全天 → 不让账本 false 覆盖它（修复后账本对齐为全天）。
    item.allDay = repairAllDayForCalendar(local.allDay, local.allDayKnown, diff.calendar.allDay);
    const r = await updateTodoWithLedgerCore(ctx, diff.calendar.id, item, '', 'reconcile', local.id);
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

// ---------------- 对外的 4 个修复入口：整批持 SYNC_GATE + 跨进程 app_write.lock（内部调 *Core，不重入取锁） ----------------

async function acquireRepairLock(ctx: common.UIAbilityContext): Promise<(() => void) | null> {
  try {
    return await acquireAppWrite(ctx);
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'repair skipped: app_write lock busy');
    return null;
  }
}

export async function applyMissing(ctx: common.UIAbilityContext, diffs: DiffItem[]): Promise<RepairResult> {
  const release = await acquireRepairLock(ctx);
  if (release === null) {
    return new RepairResult(0, 0, 'busy');
  }
  try {
    return await applyMissingCore(ctx, diffs);
  } finally {
    release();
  }
}

export async function applyExtra(ctx: common.UIAbilityContext, diffs: DiffItem[]): Promise<RepairResult> {
  const release = await acquireRepairLock(ctx);
  if (release === null) {
    return new RepairResult(0, 0, 'busy');
  }
  try {
    return await applyExtraCore(ctx, diffs);
  } finally {
    release();
  }
}

export async function applyChanged(ctx: common.UIAbilityContext, diffs: DiffItem[]): Promise<RepairResult> {
  const release = await acquireRepairLock(ctx);
  if (release === null) {
    return new RepairResult(0, 0, 'busy');
  }
  try {
    return await applyChangedCore(ctx, diffs);
  } finally {
    release();
  }
}

export async function applyRemoved(ctx: common.UIAbilityContext, diffs: DiffItem[]): Promise<RepairResult> {
  const release = await acquireRepairLock(ctx);
  if (release === null) {
    return new RepairResult(0, 0, 'busy');
  }
  try {
    return await applyRemovedCore(ctx, diffs);
  } finally {
    release();
  }
}

/**
 * 手动修复整批：「重新对账 + 选目标 + 应用修复」放在同一个临界区（B2 返工）。
 * 一次拿齐 SYNC_GATE + app_write.lock + ntfy_catchup.lock（非阻塞），锁内重新对账（手动模式：
 * 收尾 pending / 首次基线导入 / 只读比对），再只用这一轮刚算出来的差异调对应 *Core；
 * 释放锁后另一进程/另一个写入口不可能在「重新对账」与「修复」之间插进来，消除旧版
 * ReconcilePage「先 runReconcile 放锁、再 apply* 重新取锁」之间的空档。拿不到锁返回 error='busy'，不修任何东西。
 */
export async function reconcileAndRepair(ctx: common.UIAbilityContext,
  kind: number): Promise<ReconcileRepairOutcome> {
  const out = new ReconcileRepairOutcome();
  const release = await tryAcquireReconcileLocks(ctx);
  if (release === null) {
    hilog.info(LOG_DOMAIN, LOG_TAG, 'reconcileAndRepair busy (app_write lock held by another writer)');
    out.runOk = false;
    out.error = 'busy';
    return out;
  }
  try {
    const run = await runReconcileLocked(ctx, false);
    if (!run.ok || run.report === null) {
      out.runOk = false;
      out.error = run.error;
      return out;
    }
    out.runOk = true;
    out.report = run.report;
    const targets: DiffItem[] = [];
    for (let i = 0; i < run.report.diffs.length; i++) {
      if (run.report.diffs[i].kind === kind) {
        targets.push(run.report.diffs[i]);
      }
    }
    out.hasTargets = targets.length > 0;
    if (!out.hasTargets) {
      return out;
    }
    if (kind === DIFF_MISSING) {
      out.repair = await applyMissingCore(ctx, targets);
    } else if (kind === DIFF_EXTRA) {
      out.repair = await applyExtraCore(ctx, targets);
    } else if (kind === DIFF_CHANGED) {
      out.repair = await applyChangedCore(ctx, targets);
    } else if (kind === DIFF_REMOVED) {
      out.repair = await applyRemovedCore(ctx, targets);
    } else {
      out.repair = new RepairResult(0, 0, '');
    }
    return out;
  } finally {
    release();
  }
}
