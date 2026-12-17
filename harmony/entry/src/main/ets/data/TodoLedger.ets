/**
 * 本地账本（对齐 Android 3.22.0 data/TodoStore.kt 的职责：记「清单里应该有哪些待办」）。
 *
 * 鸿蒙没有 SQLite 版的 TodoStore，这里用 Preferences（bellnote_harmony）里一个 JSON 字符串键 `todo_ledger` 存账本：
 * 字段对齐 TodoSpec（title / startMillis / durationMinutes / note / repeat）+ 系统日历事件 eventId + 本机账本 id。
 * 读失败/解析失败返回 null（调用方必须当成「读账本失败」，不能当成空账本去基线导入或修复）。
 * 与 Android 的差异（如实写）：没有同步，所以不存墓碑行/同步版本；删除时直接把账本行移除。
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LedgerEntry, sameTitle } from '../model/ReconcileModel';
import { TodoItem } from '../model/TodoModel';

const LOG_DOMAIN = 0x0001;
const LOG_TAG = 'BellnoteLedger';
const PREFS_NAME = 'bellnote_harmony';

/** 账本 JSON 键（Preferences 里是一条 string）。 */
export const LEDGER_KEY = 'todo_ledger';
/** 首次对账基线导入是否已做（与 Android Prefs.KEY_BASELINE_DONE 同名）。 */
export const LEDGER_BASELINE_KEY = 'reconcile_baseline_done';
/** 上次对账时间 / 摘要（与 Android Prefs 同名，HealthPage「最近状态」会读它们）。 */
export const RECONCILE_LAST_AT_KEY = 'reconcile_last_at';
export const RECONCILE_LAST_SUMMARY_KEY = 'reconcile_last_summary';

async function getPrefs(ctx: common.UIAbilityContext): Promise<preferences.Preferences> {
  return await preferences.getPreferences(ctx, { name: PREFS_NAME });
}

function toEntry(src: LedgerEntry): LedgerEntry {
  const e = new LedgerEntry();
  e.id = typeof src.id === 'number' ? src.id : 0;
  e.title = typeof src.title === 'string' ? src.title : '';
  e.startMillis = typeof src.startMillis === 'number' ? src.startMillis : 0;
  e.durationMinutes = typeof src.durationMinutes === 'number' ? src.durationMinutes : 0;
  e.note = typeof src.note === 'string' ? src.note : '';
  e.repeat = typeof src.repeat === 'string' && src.repeat.length > 0 ? src.repeat : '不重复';
  e.eventId = typeof src.eventId === 'string' ? src.eventId : '';
  e.source = typeof src.source === 'string' ? src.source : 'manual';
  e.createdAt = typeof src.createdAt === 'number' ? src.createdAt : 0;
  e.updatedAt = typeof src.updatedAt === 'number' ? src.updatedAt : 0;
  return e;
}

/** 读账本。返回 null = 读/解析失败（不是空账本）。 */
export async function loadLedger(ctx: common.UIAbilityContext): Promise<LedgerEntry[] | null> {
  try {
    const p = await getPrefs(ctx);
    const raw = await p.get(LEDGER_KEY, '') as string;
    if (raw === undefined || raw === null || raw.length === 0) {
      return [];
    }
    const parsed = JSON.parse(raw) as LedgerEntry[];
    if (parsed === null || parsed === undefined) {
      return [];
    }
    const out: LedgerEntry[] = [];
    for (let i = 0; i < parsed.length; i++) {
      const s = parsed[i];
      if (s === null || s === undefined) {
        continue;
      }
      out.push(toEntry(s));
    }
    return out;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'loadLedger error=%{public}s', JSON.stringify(e));
    return null;
  }
}

/** 写账本（整份 JSON 落盘再 flush）；失败返回 false。 */
export async function saveLedger(ctx: common.UIAbilityContext, list: LedgerEntry[]): Promise<boolean> {
  try {
    const p = await getPrefs(ctx);
    await p.put(LEDGER_KEY, JSON.stringify(list));
    await p.flush();
    return true;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'saveLedger error=%{public}s', JSON.stringify(e));
    return false;
  }
}

export async function baselineDone(ctx: common.UIAbilityContext): Promise<boolean> {
  try {
    const p = await getPrefs(ctx);
    return await p.get(LEDGER_BASELINE_KEY, false) as boolean;
  } catch (e) {
    return false;
  }
}

export async function setBaselineDone(ctx: common.UIAbilityContext, done: boolean): Promise<boolean> {
  try {
    const p = await getPrefs(ctx);
    await p.put(LEDGER_BASELINE_KEY, done);
    await p.flush();
    return true;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'setBaselineDone error=%{public}s', JSON.stringify(e));
    return false;
  }
}

/** 记下上次对账的时间与摘要（对齐 ReconcileRunner.check 写 Prefs.lastReconcileAt/Summary）。 */
export async function saveLastReconcile(ctx: common.UIAbilityContext, at: number, summary: string): Promise<void> {
  try {
    const p = await getPrefs(ctx);
    await p.put(RECONCILE_LAST_AT_KEY, at);
    await p.put(RECONCILE_LAST_SUMMARY_KEY, summary);
    await p.flush();
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'saveLastReconcile error=%{public}s', JSON.stringify(e));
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

function applyTodoToEntry(e: LedgerEntry, item: TodoItem, now: number): void {
  e.title = item.title;
  e.startMillis = item.startMillis;
  e.durationMinutes = item.durationMinutes;
  e.note = item.note;
  e.repeat = item.repeat;
  e.updatedAt = now;
}

/**
 * 写日历成功后记一笔（对齐 Android TodoStore.record(spec, eventId, source)）：
 * 先按 eventId 找同一行，再按「同标题 + 同开始时间」找同一行（同一条重复记不会变两条）；都没有就新增。
 * 同一 eventId 只归一行：别的行已绑这个 eventId 时不把 eventId 绑过来（对齐 Android M1 的保守做法）。
 */
export async function recordLedgerNew(ctx: common.UIAbilityContext, item: TodoItem, eventId: string,
  source: string): Promise<boolean> {
  if (eventId.length === 0 || eventId === '0') {
    return false;
  }
  const list = await loadLedger(ctx);
  if (list === null) {
    return false;
  }
  const now = Date.now();
  let target = -1;
  for (let i = 0; i < list.length; i++) {
    if (list[i].eventId === eventId) {
      target = i;
      break;
    }
  }
  if (target < 0) {
    for (let i = 0; i < list.length; i++) {
      if (list[i].eventId.length === 0 && sameTitle(list[i].title, item.title) &&
        list[i].startMillis === item.startMillis) {
        target = i;
        break;
      }
    }
  }
  if (target >= 0) {
    applyTodoToEntry(list[target], item, now);
    list[target].eventId = eventId;
    list[target].source = source;
  } else {
    const e = new LedgerEntry();
    e.id = nextLedgerId(list);
    applyTodoToEntry(e, item, now);
    e.eventId = eventId;
    e.source = source;
    e.createdAt = now;
    list.push(e);
  }
  return await saveLedger(ctx, list);
}

/**
 * 编辑已有待办保存后同步账本（对齐 Android TodoStore.updateByEventId）：
 * 只更新 eventId 等于 oldEventId 的账本行的内容，并把 eventId 跟到 newEventId（改回不重复时日历可能重建出新事件 id）。
 * 找不到对应行就什么都不做（不凭空造行：基线导入/对账会把它暴露出来）。
 */
export async function ledgerAfterUpdate(ctx: common.UIAbilityContext, oldEventId: string, item: TodoItem,
  newEventId: string): Promise<boolean> {
  if (oldEventId.length === 0 || oldEventId === '0') {
    return false;
  }
  const list = await loadLedger(ctx);
  if (list === null) {
    return false;
  }
  let changed = false;
  const now = Date.now();
  for (let i = 0; i < list.length; i++) {
    if (list[i].eventId === oldEventId) {
      applyTodoToEntry(list[i], item, now);
      list[i].eventId = newEventId.length > 0 ? newEventId : oldEventId;
      changed = true;
    }
  }
  if (!changed) {
    return true;
  }
  return await saveLedger(ctx, list);
}

/** 从 App 里删掉日历事件后同步账本（对齐 Android TodoStore.markDeletedByEventIds）：移除对应账本行。 */
export async function ledgerRemoveByEventId(ctx: common.UIAbilityContext, eventId: string): Promise<boolean> {
  if (eventId.length === 0 || eventId === '0') {
    return true;
  }
  const list = await loadLedger(ctx);
  if (list === null) {
    return false;
  }
  const rest: LedgerEntry[] = [];
  let removed = false;
  for (let i = 0; i < list.length; i++) {
    if (list[i].eventId === eventId) {
      removed = true;
    } else {
      rest.push(list[i]);
    }
  }
  if (!removed) {
    return true;
  }
  return await saveLedger(ctx, rest);
}
