/**
 * 对账引擎 —— 对齐 Android 3.22.0 ReconcileRunner.check + Reconciler.run / applyMissing / applyExtra /
 * applyChanged / applyRemoved 的真实行为：
 *   1) 读本应用写进系统日历的事件（loadCalendarTodos；读失败 → error='calendar'，绝不当作「日历没有」）；
 *   2) 读本地账本（Preferences todo_ledger；读失败 → error='ledger'）；
 *   3) 首次对账（reconcile_baseline_done=false）：把日历里现有的本应用待办收进账本当基线（对齐 importBaselineIfNeeded）；
 *   4) 纯比对（compare）→ report；写 reconcile_last_at / reconcile_last_summary（同 Android Prefs 键名）。
 * 修复动作全部手动触发、只针对传入的差异列表；每做一条都落盘并在下一轮重新读日历/账本重新报告。
 * 鸿蒙未做跨设备同步 → pendingSyncIds 恒为空集；未做定时对账/差异通知（原生版尚无对应引擎）。
 */
import { common } from '@kit.AbilityKit';
import {
  addCalendarTodo, deleteCalendarTodo, loadCalendarTodos, updateCalendarTodo
} from './CalendarStore';
import {
  baselineDone, LEDGER_BASELINE_KEY, loadLedger, saveLedger, saveLastReconcile, setBaselineDone
} from './TodoLedger';
import {
  compare, DIFF_CHANGED, DIFF_EXTRA, DIFF_MISSING, DIFF_REMOVED, DiffItem, LedgerEntry,
  ledgerFromCalendar, ReconcileReport
} from '../model/ReconcileModel';
import { hilog } from '@kit.PerformanceAnalysisKit';

const LOG_DOMAIN = 0x0001;
const LOG_TAG = 'BellnoteReconcile';

export { LEDGER_BASELINE_KEY };

/** 一次对账（含首次基线导入）的结果；ok=false 时 error 说明是读日历失败还是读账本失败。 */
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

function nextLedgerId(list: LedgerEntry[]): number {
  let max = 0;
  for (let i = 0; i < list.length; i++) {
    if (list[i].id > max) {
      max = list[i].id;
    }
  }
  return max + 1;
}

/** 跑一次完整对账（读日历 → 读账本 → 首次基线导入 → 比对 → 记上次对账时间/摘要）。 */
export async function runReconcile(ctx: common.UIAbilityContext): Promise<ReconcileRunResult> {
  const cal = await loadCalendarTodos(ctx);
  if (!cal.ok) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'runReconcile calendar read failed');
    return new ReconcileRunResult(false, 'calendar', null);
  }
  const ledger = await loadLedger(ctx);
  if (ledger === null) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'runReconcile ledger read failed');
    return new ReconcileRunResult(false, 'ledger', null);
  }

  // 首次对账：把日历里现有的本应用待办收进账本当基线（已按 eventId 在账本里的不重复导）
  let imported = 0;
  const done = await baselineDone(ctx);
  if (!done) {
    const now = Date.now();
    for (let i = 0; i < cal.items.length; i++) {
      const item = cal.items[i];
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

  const diffs = compare(ledger, cal.items);
  const checkedAt = Date.now();
  const report = new ReconcileReport(ledger.length, cal.items.length, diffs, imported, checkedAt);
  await saveLastReconcile(ctx, checkedAt, report.summary());
  hilog.info(LOG_DOMAIN, LOG_TAG, 'reconcile local=%{public}d calendar=%{public}d diffs=%{public}d imported=%{public}d',
    report.localCount, report.calendarCount, report.diffs.length, report.baselineImported);
  return new ReconcileRunResult(true, '', report);
}

/**
 * 补齐缺失：把清单里有、日历里没有的（kind=MISSING）写回日历；写成功一条就把新 eventId 回写账本。
 * 返回真正补上的条数；读账本失败返回 -1。
 */
export async function applyMissing(ctx: common.UIAbilityContext, diffs: DiffItem[]): Promise<number> {
  const ledger = await loadLedger(ctx);
  if (ledger === null) {
    return -1;
  }
  let done = 0;
  for (let i = 0; i < diffs.length; i++) {
    const diff = diffs[i];
    if (diff.kind !== DIFF_MISSING || diff.local === null) {
      continue;
    }
    const local = diff.local;
    const eventId = await addCalendarTodo(ctx, local.toTodoItem());
    if (eventId.length === 0) {
      continue;
    }
    let attached = false;
    for (let j = 0; j < ledger.length; j++) {
      if (ledger[j].id === local.id) {
        ledger[j].eventId = eventId;
        ledger[j].source = 'reconcile';
        ledger[j].updatedAt = Date.now();
        attached = true;
        break;
      }
    }
    if (attached && await saveLedger(ctx, ledger)) {
      done++;
    } else {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'applyMissing ledger attach failed localId=%{public}d', local.id);
    }
  }
  hilog.info(LOG_DOMAIN, LOG_TAG, 'applyMissing done=%{public}d', done);
  return done;
}

/**
 * 清理多余：删掉日历里有、本地清单里没有的（kind=EXTRA，全部是本应用写进去的事件）。
 * 每条删成功才计数；同时把账本里可能残留的同 eventId 行去掉。
 */
export async function applyExtra(ctx: common.UIAbilityContext, diffs: DiffItem[]): Promise<number> {
  let done = 0;
  const deletedIds: string[] = [];
  for (let i = 0; i < diffs.length; i++) {
    const diff = diffs[i];
    if (diff.kind !== DIFF_EXTRA || diff.calendar === null) {
      continue;
    }
    const ok = await deleteCalendarTodo(ctx, diff.calendar.id);
    if (ok) {
      deletedIds.push(diff.calendar.id);
      done++;
    }
  }
  if (deletedIds.length > 0) {
    const ledger = await loadLedger(ctx);
    if (ledger !== null) {
      const rest: LedgerEntry[] = [];
      let changed = false;
      for (let i = 0; i < ledger.length; i++) {
        if (deletedIds.indexOf(ledger[i].eventId) >= 0) {
          changed = true;
        } else {
          rest.push(ledger[i]);
        }
      }
      if (changed) {
        await saveLedger(ctx, rest);
      }
    }
  }
  hilog.info(LOG_DOMAIN, LOG_TAG, 'applyExtra done=%{public}d', done);
  return done;
}

/**
 * 修正不一致：以本地清单为准，把日历里对不上的那条改回账本内容（时间/时长/重复/标题），
 * 改成功一条就把（可能重建后的新）eventId 回写账本。读账本失败返回 -1。
 */
export async function applyChanged(ctx: common.UIAbilityContext, diffs: DiffItem[]): Promise<number> {
  const ledger = await loadLedger(ctx);
  if (ledger === null) {
    return -1;
  }
  let done = 0;
  for (let i = 0; i < diffs.length; i++) {
    const diff = diffs[i];
    if (diff.kind !== DIFF_CHANGED || diff.local === null || diff.calendar === null) {
      continue;
    }
    const local = diff.local;
    const updatedId = await updateCalendarTodo(ctx, diff.calendar.id, local.toTodoItem());
    if (updatedId.length === 0) {
      continue;
    }
    let attached = false;
    for (let j = 0; j < ledger.length; j++) {
      if (ledger[j].id === local.id) {
        ledger[j].eventId = updatedId;
        ledger[j].updatedAt = Date.now();
        attached = true;
        break;
      }
    }
    if (attached && await saveLedger(ctx, ledger)) {
      done++;
    } else {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'applyChanged ledger attach failed localId=%{public}d', local.id);
    }
  }
  hilog.info(LOG_DOMAIN, LOG_TAG, 'applyChanged done=%{public}d', done);
  return done;
}

/**
 * 清掉已删：之前写进过日历、现在日历里已经被删的条目（kind=REMOVED）从本地清单移除。
 * 只改本地账本（日历里本来就没有了）；返回移除条数，读/写失败返回 -1。
 */
export async function applyRemoved(ctx: common.UIAbilityContext, diffs: DiffItem[]): Promise<number> {
  const ledger = await loadLedger(ctx);
  if (ledger === null) {
    return -1;
  }
  const removeIds: number[] = [];
  for (let i = 0; i < diffs.length; i++) {
    const diff = diffs[i];
    if (diff.kind === DIFF_REMOVED && diff.local !== null) {
      removeIds.push(diff.local.id);
    }
  }
  if (removeIds.length === 0) {
    return 0;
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
    return -1;
  }
  hilog.info(LOG_DOMAIN, LOG_TAG, 'applyRemoved done=%{public}d', removed);
  return removed;
}
