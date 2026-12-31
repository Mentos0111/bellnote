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
/** 纳入管理的账本来源（对齐 Android TodoStore.SOURCE_BASELINE）；首次对账基线导入也用它。 */
export const SOURCE_BASELINE = 'baseline';
/** 首次对账基线导入是否已做（与 Android Prefs.KEY_BASELINE_DONE 同名）。 */
export const LEDGER_BASELINE_KEY = 'reconcile_baseline_done';
/** 上次对账时间 / 摘要（与 Android Prefs 同名，HealthPage「最近状态」会读它们）。 */
export const RECONCILE_LAST_AT_KEY = 'reconcile_last_at';
export const RECONCILE_LAST_SUMMARY_KEY = 'reconcile_last_summary';

async function getPrefs(ctx: common.UIAbilityContext): Promise<preferences.Preferences> {
  return await preferences.getPreferences(ctx, { name: PREFS_NAME });
}

/** 写账本的结果码：0 成功 / 1 读写失败 / 2 账本里找不到要改的那一行。 */
export const LEDGER_WRITE_OK = 0;
export const LEDGER_WRITE_FAILED = 1;
export const LEDGER_WRITE_NOT_FOUND = 2;

function isNum(v: number): boolean {
  return typeof v === 'number' && Number.isFinite(v);
}

/**
 * 读账本。返回 null = 读/解析失败（不是空账本）。
 * JSON 语法合法但结构不对（非数组 / 含 null / 缺字段 / 字段类型不对）也整份返回 null：
 * 否则坏账本会被当成「空清单」，baseline_done=true 时把日历里全部待办判成「多」并有被清理掉的风险。
 * 绝不跳过坏元素继续用剩下的行。
 */
export async function loadLedger(ctx: common.UIAbilityContext): Promise<LedgerEntry[] | null> {
  try {
    const p = await getPrefs(ctx);
    const raw = await p.get(LEDGER_KEY, '') as string;
    if (raw === undefined || raw === null || raw.length === 0) {
      return [];
    }
    const parsed = JSON.parse(raw) as LedgerEntry[];
    if (!Array.isArray(parsed)) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'loadLedger invalid: not array');
      return null;
    }
    const out: LedgerEntry[] = [];
    for (let i = 0; i < parsed.length; i++) {
      const s = parsed[i];
      if (s === null || s === undefined) {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'loadLedger invalid: null row at %{public}d', i);
        return null;
      }
      if (typeof s !== 'object' || Array.isArray(s)) {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'loadLedger invalid: non-object row at %{public}d', i);
        return null;
      }
      if (!isNum(s.id) || !isNum(s.startMillis) || !isNum(s.durationMinutes) ||
        !isNum(s.createdAt) || !isNum(s.updatedAt) ||
        typeof s.title !== 'string' || typeof s.note !== 'string' || typeof s.repeat !== 'string' ||
        typeof s.eventId !== 'string' || typeof s.source !== 'string') {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'loadLedger invalid: bad field type at %{public}d', i);
        return null;
      }
      if (s.allDay !== undefined && typeof s.allDay !== 'boolean') {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'loadLedger invalid: bad allDay at %{public}d', i);
        return null;
      }
      const e = new LedgerEntry();
      e.id = s.id;
      e.title = s.title;
      e.startMillis = s.startMillis;
      e.durationMinutes = s.durationMinutes;
      e.note = s.note;
      e.repeat = s.repeat;
      e.allDay = s.allDay === true;
      // 旧账本行没有 allDay 这一列：记为「未知」（false），不能当权威 false 去对账/写回日历。
      e.allDayKnown = s.allDay !== undefined;
      e.eventId = s.eventId;
      e.source = s.source;
      e.createdAt = s.createdAt;
      e.updatedAt = s.updatedAt;
      out.push(e);
    }
    return out;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'loadLedger error=%{public}s', JSON.stringify(e));
    return null;
  }
}

/**
 * 账本一行 → JSON 字符串（字段顺序与原来 JSON.stringify 一致）。
 * allDay 只有在「已知」时才写出；未知行保持旧格式（缺这一列），避免把旧行悄悄写成 false。
 */
function ledgerRowJson(e: LedgerEntry): string {
  const parts: string[] = [];
  parts.push('"id":' + JSON.stringify(e.id));
  parts.push('"title":' + JSON.stringify(e.title));
  parts.push('"startMillis":' + JSON.stringify(e.startMillis));
  parts.push('"durationMinutes":' + JSON.stringify(e.durationMinutes));
  parts.push('"note":' + JSON.stringify(e.note));
  parts.push('"repeat":' + JSON.stringify(e.repeat));
  if (e.allDayKnown) {
    parts.push('"allDay":' + (e.allDay ? 'true' : 'false'));
  }
  parts.push('"eventId":' + JSON.stringify(e.eventId));
  parts.push('"source":' + JSON.stringify(e.source));
  parts.push('"createdAt":' + JSON.stringify(e.createdAt));
  parts.push('"updatedAt":' + JSON.stringify(e.updatedAt));
  return '{' + parts.join(',') + '}';
}

/** 整份账本序列化：未知 allDay 的行不写 allDay，已知行显式写 true/false（含 allDayKnown 字段本身不落盘）。 */
export function serializeLedger(list: LedgerEntry[]): string {
  const rows: string[] = [];
  for (let i = 0; i < list.length; i++) {
    rows.push(ledgerRowJson(list[i]));
  }
  return '[' + rows.join(',') + ']';
}

/** 写账本（整份 JSON 落盘再 flush）；失败返回 false。 */
export async function saveLedger(ctx: common.UIAbilityContext, list: LedgerEntry[]): Promise<boolean> {
  try {
    const p = await getPrefs(ctx);
    await p.put(LEDGER_KEY, serializeLedger(list));
    await p.flush();
    return true;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'saveLedger error=%{public}s', JSON.stringify(e));
    return false;
  }
}

/**
 * 活跃账本行里「已经绑了系统日历事件」的 eventId 集合（对齐 Android TodoStore.activeEventIds）。
 * 读账本失败返回 null（不能当空集：首页会丢已纳入项、对账会误判）。空 / '0' / 非正数不算。
 */
export async function activeLedgerEventIds(ctx: common.UIAbilityContext): Promise<Set<string> | null> {
  const list = await loadLedger(ctx);
  if (list === null) {
    return null;
  }
  const out: Set<string> = new Set<string>();
  for (let i = 0; i < list.length; i++) {
    const id = list[i].eventId;
    if (id.length === 0 || id === '0') {
      continue;
    }
    const n = Number(id);
    if (Number.isFinite(n) && n > 0) {
      out.add(id);
    }
  }
  return out;
}

/**
 * 首次基线导入标记。三态：true / false / null（读失败）。
 * 读失败时不能当成 false（会被当首次对账重新导基线、掩盖问题），调用方必须整轮报错。
 */
export async function baselineDone(ctx: common.UIAbilityContext): Promise<boolean | null> {
  try {
    const p = await getPrefs(ctx);
    const v = await p.get(LEDGER_BASELINE_KEY, false) as boolean;
    if (typeof v !== 'boolean') {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'baselineDone invalid type');
      return null;
    }
    return v;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'baselineDone error=%{public}s', JSON.stringify(e));
    return null;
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
  e.allDay = item.allDay;
  // 写入用的 item 来自编辑/日历/对账，全天属性是明确的（补齐/更新会把它写进日历与账本）。
  e.allDayKnown = true;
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
  newEventId: string): Promise<number> {
  if (oldEventId.length === 0 || oldEventId === '0') {
    return LEDGER_WRITE_NOT_FOUND;
  }
  const list = await loadLedger(ctx);
  if (list === null) {
    return LEDGER_WRITE_FAILED;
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
    // 找不到对应行绝不能默默当成功：调用方必须显式处理（不再 toast 成功）
    return LEDGER_WRITE_NOT_FOUND;
  }
  return (await saveLedger(ctx, list)) ? LEDGER_WRITE_OK : LEDGER_WRITE_FAILED;
}

/**
 * 按账本 id 回填日历 eventId（对账修复用：差异里带的是 ledger.id，比按标题猜更准，同标题同时刻的合法重复不会串行）。
 * 找不到那一行返回 NOT_FOUND，读写失败返回 FAILED。
 */
export async function ledgerAttachById(ctx: common.UIAbilityContext, ledgerId: number, item: TodoItem,
  eventId: string, source: string): Promise<number> {
  if (eventId.length === 0 || eventId === '0') {
    return LEDGER_WRITE_FAILED;
  }
  const list = await loadLedger(ctx);
  if (list === null) {
    return LEDGER_WRITE_FAILED;
  }
  for (let i = 0; i < list.length; i++) {
    if (list[i].id === ledgerId) {
      applyTodoToEntry(list[i], item, Date.now());
      list[i].eventId = eventId;
      list[i].source = source;
      return (await saveLedger(ctx, list)) ? LEDGER_WRITE_OK : LEDGER_WRITE_FAILED;
    }
  }
  return LEDGER_WRITE_NOT_FOUND;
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
