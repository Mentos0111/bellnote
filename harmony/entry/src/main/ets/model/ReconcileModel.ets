import { T } from '../theme/Theme';
/**
 * 「对账」纯逻辑 —— 对齐 Android 3.22.0 data/Reconciler.kt 的差异模型。
 *
 * 本地账本（LedgerEntry，落 Preferences）是「清单里应该有的」，系统日历里实际读到的是「实际落地的」。
 * 这里只做纯比对，不碰日历、不写盘。pendingSyncIds（跨设备同步待重试）在鸿蒙尚未做同步 → 恒为空集。
 */
import { TodoItem } from './TodoModel';

/** 差异类型（数值对齐 Android DiffKind 顺序：MISSING / CHANGED / EXTRA / REMOVED）。 */
export const DIFF_MISSING = 0;
export const DIFF_CHANGED = 1;
export const DIFF_EXTRA = 2;
export const DIFF_REMOVED = 3;

/** Android DiffKind.badge 的四色徽章文字。 */
export function diffBadge(kind: number): string {
  if (kind === DIFF_MISSING) {
    return '缺';
  }
  if (kind === DIFF_CHANGED) {
    return '改';
  }
  if (kind === DIFF_EXTRA) {
    return '多';
  }
  return '删';
}

/** 对账差异徽章的字色：Android DiffAdapter 里是 Color.WHITE；「改」的底色在深色跟 bnPrimary 走，字也要跟 bnOnPrimary。 */
export function diffInk(kind: number): string {
  return kind === DIFF_CHANGED ? T.onPrimary : '#FFFFFF';
}

/** Android DiffAdapter.colorFor。 */
export function diffColor(kind: number): string {
  if (kind === DIFF_MISSING) {
    return '#D93025';
  }
  if (kind === DIFF_EXTRA) {
    return '#EF8F32';
  }
  if (kind === DIFF_CHANGED) {
    return T.primary;
  }
  return '#8A8A8A';
}

/**
 * 本地账本里的一条待办（对齐 Android TodoStore.LocalTodo 的字段：title/start/duration/note/repeat + eventId）。
 * id 是本机账本自增号；eventId 是系统日历事件 id 的字符串（空 / '0' 表示还没写进日历）。
 * source 只用于排查：manual / baseline / reconcile。
 */
export class LedgerEntry {
  id: number = 0;
  title: string = '';
  startMillis: number = 0;
  durationMinutes: number = 0;
  note: string = '';
  repeat: string = '不重复';
  /** 全天事件（3.22.4 起入账；只作展示/携带，是否可信看 allDayKnown）。 */
  allDay: boolean = false;
  /**
   * 账本里是否「明确写过 allDay」。旧账本行没有这一列 → loadLedger 置 false（未知），
   * 不能直接当权威 false 去比较/写日历；要由对账按日历事件 isAllDay 回填（有证据才变已知）。
   * 新建/改写出来的行默认 true（都是明确写入的）。
   */
  allDayKnown: boolean = true;
  eventId: string = '';
  source: string = 'manual';
  createdAt: number = 0;
  updatedAt: number = 0;

  /** 账本内容是「清单里应该有」的那份；补齐/修正时以它为准写进日历。 */
  toTodoItem(): TodoItem {
    return new TodoItem(this.eventId, this.title, this.startMillis, this.durationMinutes, this.note, this.repeat,
      this.allDay);
  }
}

/** 从日历待办造一条账本条目（首次基线导入用）。 */
export function ledgerFromCalendar(item: TodoItem, source: string, id: number, now: number): LedgerEntry {
  const e = new LedgerEntry();
  e.id = id;
  e.title = item.title;
  e.startMillis = item.startMillis;
  e.durationMinutes = item.durationMinutes;
  e.note = item.note;
  e.repeat = item.repeat;
  e.allDay = item.allDay;
  e.eventId = item.id;
  e.source = source;
  e.createdAt = now;
  e.updatedAt = now;
  return e;
}

/** 一条差异（对齐 Android DiffItem）。 */
export class DiffItem {
  kind: number = DIFF_MISSING;
  title: string = '';
  startMillis: number = 0;
  local: LedgerEntry | null = null;
  calendar: TodoItem | null = null;
  detail: string = '';

  constructor(kind: number, title: string, startMillis: number, local: LedgerEntry | null,
    calendar: TodoItem | null, detail: string) {
    this.kind = kind;
    this.title = title;
    this.startMillis = startMillis;
    this.local = local;
    this.calendar = calendar;
    this.detail = detail;
  }
}

/** 一次对账的结果（对齐 Android ReconcileReport 的对外字段）。 */
export class ReconcileReport {
  localCount: number = 0;
  calendarCount: number = 0;
  diffs: DiffItem[] = [];
  baselineImported: number = 0;
  checkedAt: number = 0;

  constructor(localCount: number, calendarCount: number, diffs: DiffItem[], baselineImported: number,
    checkedAt: number) {
    this.localCount = localCount;
    this.calendarCount = calendarCount;
    this.diffs = diffs;
    this.baselineImported = baselineImported;
    this.checkedAt = checkedAt;
  }

  consistent(): boolean {
    return this.diffs.length === 0;
  }

  countOf(kind: number): number {
    let n = 0;
    for (let i = 0; i < this.diffs.length; i++) {
      if (this.diffs[i].kind === kind) {
        n++;
      }
    }
    return n;
  }

  /** Android ReconcileReport.summary：一致 / 「缺 N · 已删 N · 多 N · 不一致 N」。 */
  summary(): string {
    if (this.diffs.length === 0) {
      return '一致';
    }
    const parts: string[] = [];
    const missing = this.countOf(DIFF_MISSING);
    const removed = this.countOf(DIFF_REMOVED);
    const extra = this.countOf(DIFF_EXTRA);
    const changed = this.countOf(DIFF_CHANGED);
    if (missing > 0) {
      parts.push('缺 ' + missing.toString());
    }
    if (removed > 0) {
      parts.push('已删 ' + removed.toString());
    }
    if (extra > 0) {
      parts.push('多 ' + extra.toString());
    }
    if (changed > 0) {
      parts.push('不一致 ' + changed.toString());
    }
    return parts.join(' · ');
  }
}

/** Android TitleKey.normalize：trim + 连续空白压一个半角空格。 */
export function normalizeTitle(raw: string): string {
  return raw.trim().replace(/[\s\u3000]+/g, ' ');
}

/** Android TitleKey.same：压缩空白后忽略大小写相同，或去掉所有空白后忽略大小写相同。 */
export function sameTitle(first: string, second: string): boolean {
  const a = normalizeTitle(first);
  const b = normalizeTitle(second);
  if (a.toLowerCase() === b.toLowerCase()) {
    return true;
  }
  return a.split(' ').join('').toLowerCase() === b.split(' ').join('').toLowerCase();
}

function two(n: number): string {
  return n < 10 ? '0' + n.toString() : n.toString();
}

/** Android Reconciler 的私有 format：MM-dd HH:mm。 */
export function shortTime(millis: number): string {
  const d = new Date(millis);
  return two(d.getMonth() + 1) + '-' + two(d.getDate()) + ' ' + two(d.getHours()) + ':' + two(d.getMinutes());
}

/** Android Reconciler.describeChange：同一条（按 eventId / 标题+时间配上）的内容差异。 */
export function describeChange(local: LedgerEntry, calendar: TodoItem): string {
  const parts: string[] = [];
  if (local.startMillis !== calendar.startMillis) {
    parts.push('时间 ' + shortTime(local.startMillis) + ' → ' + shortTime(calendar.startMillis));
  }
  if (local.durationMinutes !== calendar.durationMinutes) {
    parts.push('时长 ' + local.durationMinutes.toString() + ' → ' + calendar.durationMinutes.toString() + ' 分钟');
  }
  if (local.repeat !== calendar.repeat) {
    parts.push('重复 ' + local.repeat + ' → ' + calendar.repeat);
  }
  // 只有账本明确写过全天属性时才比较：旧账本缺列（未知）不能当成 false 去报/去覆盖。
  if (local.allDayKnown && local.allDay !== calendar.allDay) {
    parts.push('全天 ' + (local.allDay ? '全天' : '定时') + ' → ' + (calendar.allDay ? '全天' : '定时'));
  }
  if (!sameTitle(local.title, calendar.title)) {
    parts.push('标题「' + calendar.title + '」');
  }
  return parts.length === 0 ? '' : parts.join('，');
}

/**
 * 旧账本回填全天属性（纯逻辑，只改入参 ledger，不碰日历/磁盘）：
 * 只处理「没有明确写过 allDay」的行；按 eventId 精确配对日历事件（不按标题猜），
 * 用日历事件的 isAllDay 真值回填并标为已知。日历里找不到对应事件、eventId 无效的行保持未知、不改写。
 * 返回本次从「未知」变为「已知」的行数（>0 表示调用方应持久化；后台只读对账只在内存用）。
 */
export function backfillAllDayFromCalendar(ledger: LedgerEntry[], calendar: TodoItem[]): number {
  let resolved = 0;
  for (let i = 0; i < ledger.length; i++) {
    const e = ledger[i];
    if (e.allDayKnown) {
      continue;
    }
    if (e.eventId.length === 0 || e.eventId === '0') {
      continue;
    }
    for (let j = 0; j < calendar.length; j++) {
      const c = calendar[j];
      if (c.id === e.eventId) {
        e.allDay = c.allDay === true;
        e.allDayKnown = true;
        resolved++;
        break;
      }
    }
  }
  return resolved;
}

/**
 * 对账修复时写回日历/账本的全天值（纯决策）：只升不降。
 * - 日历已经是全天 → 不能被账本里的 false 覆盖（返回 true，修复后账本也跟真值）；
 * - 账本明确全天、日历是定时 → 返回 true（把日历修成全天）；
 * - 账本未知 → 以日历为准，不把未知当 false 主动写定时（这类行调用方会保守跳过修复）。
 */
export function repairAllDayForCalendar(localAllDay: boolean, localAllDayKnown: boolean,
  calendarAllDay: boolean): boolean {
  if (!localAllDayKnown) {
    return calendarAllDay === true;
  }
  return localAllDay === true || calendarAllDay === true;
}

/**
 * 纯比对（逐行对齐 Android Reconciler.compare，未做同步所以 pendingSyncIds 为空）：
 * 第一轮 eventId 精确配对；第二轮 标题+开始时间一致；第三轮 标题一致但时间变了 → 不一致；
 * 仍未配上的本地条目：带过 eventId → 「删」（之前写进过日历，现在没有了），否则「缺」；
 * 剩下的日历事件 → 「多」。按开始时间升序返回。
 */
export function compare(local: LedgerEntry[], calendar: TodoItem[]): DiffItem[] {
  const diffs: DiffItem[] = [];
  const usedCal: boolean[] = [];
  for (let i = 0; i < calendar.length; i++) {
    usedCal.push(false);
  }

  // 第一轮：靠 eventId 精确配对（最可靠）
  const pending: LedgerEntry[] = [];
  for (let i = 0; i < local.length; i++) {
    const item = local[i];
    let calIdx = -1;
    if (item.eventId.length > 0 && item.eventId !== '0') {
      for (let j = 0; j < calendar.length; j++) {
        if (calendar[j].id === item.eventId) {
          calIdx = j;
          break;
        }
      }
    }
    if (calIdx >= 0) {
      const cal = calendar[calIdx];
      usedCal[calIdx] = true;
      const why = describeChange(item, cal);
      if (why.length > 0) {
        diffs.push(new DiffItem(DIFF_CHANGED, item.title, item.startMillis, item, cal, why));
      }
    } else {
      pending.push(item);
    }
  }

  // 第二轮：标题 + 开始时间一致
  const unmatched: LedgerEntry[] = [];
  for (let i = 0; i < pending.length; i++) {
    const item = pending[i];
    let calIdx = -1;
    for (let j = 0; j < calendar.length; j++) {
      if (!usedCal[j] && sameTitle(calendar[j].title, item.title) &&
        calendar[j].startMillis === item.startMillis) {
        calIdx = j;
        break;
      }
    }
    if (calIdx >= 0) {
      const cal = calendar[calIdx];
      usedCal[calIdx] = true;
      const why = describeChange(item, cal);
      if (why.length > 0) {
        diffs.push(new DiffItem(DIFF_CHANGED, item.title, item.startMillis, item, cal, why));
      }
    } else {
      unmatched.push(item);
    }
  }

  // 第三轮：标题对得上但时间变了 —— 归为「不一致」而不是「缺 + 多」
  const stillMissing: LedgerEntry[] = [];
  for (let i = 0; i < unmatched.length; i++) {
    const item = unmatched[i];
    let calIdx = -1;
    for (let j = 0; j < calendar.length; j++) {
      if (!usedCal[j] && sameTitle(calendar[j].title, item.title)) {
        calIdx = j;
        break;
      }
    }
    if (calIdx >= 0) {
      const cal = calendar[calIdx];
      usedCal[calIdx] = true;
      diffs.push(new DiffItem(DIFF_CHANGED, item.title, item.startMillis, item, cal,
        '日历里是 ' + shortTime(cal.startMillis) + '，清单是 ' + shortTime(item.startMillis)));
    } else {
      stillMissing.push(item);
    }
  }

  for (let i = 0; i < stillMissing.length; i++) {
    const item = stillMissing[i];
    if (item.eventId.length > 0 && item.eventId !== '0') {
      // 曾写进日历、现在没了：多半是用户在系统日历里手动删掉的
      diffs.push(new DiffItem(DIFF_REMOVED, item.title, item.startMillis, item, null,
        '之前写进过日历，现在日历里没有了'));
    } else {
      diffs.push(new DiffItem(DIFF_MISSING, item.title, item.startMillis, item, null, '日历里没有这条'));
    }
  }

  for (let j = 0; j < calendar.length; j++) {
    if (usedCal[j]) {
      continue;
    }
    const cal = calendar[j];
    diffs.push(new DiffItem(DIFF_EXTRA, cal.title, cal.startMillis, null, cal, '本地清单里没有这条'));
  }

  diffs.sort((a: DiffItem, b: DiffItem) => a.startMillis - b.startMillis);
  return diffs;
}
