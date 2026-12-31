/** Bellnote 本地待办（对齐 Android data/TodoSpec 等语义）与首页分组/进度纯逻辑。 */
export const DEFAULT_DURATION_MINUTES: number = 5;
export const MANUAL_DEFAULT_DURATION_MINUTES: number = 60;
export const PARSED_DEFAULT_DURATION_MINUTES: number = 15;
export const DAY_MILLIS: number = 86400000;

/**
 * 编辑页保存时决定最终时长（与安卓 EventDuration.resolveEditDuration 同一规则）。
 * 编辑已有日程且时长输入框文本与打开时预填的原始时长一致（没改过）→ 保留原始时长，
 * 多日全天（如 2880）不会被上限截断；改过时长或新建 → 仍按原规则夹在 5..1440。
 * originalDurationText 为空串表示新建（没有可保留的原值）。
 */
export function resolveEditDuration(inputText: string, originalDurationText: string): number {
  const text = inputText.trim();
  const original = originalDurationText.trim();
  if (original.length > 0 && text === original) {
    const keep = parseInt(original, 10);
    if (!isNaN(keep) && keep > 0) {
      return keep;
    }
  }
  let duration = parseInt(text, 10);
  if (isNaN(duration)) {
    duration = 60;
  }
  return Math.max(5, Math.min(24 * 60, duration));
}

/**
 * 全天事件统一日期口径（对齐 Android data/AllDayDates）：逻辑日期的 UTC 零点 + 整天数分钟。
 * 读取时 UTC 零点与本地零点都认；写出与同步一律用 UTC 零点，避免同一「某月某日」在两端差一天。
 * 鸿蒙 CalendarKit 是否仍按本地日期解释 UTC 零点（真机差一天）待设备验证。
 */
export function allDayUtcStart(millis: number): number {
  const d = new Date(millis);
  if (d.getUTCHours() === 0 && d.getUTCMinutes() === 0 && d.getUTCSeconds() === 0 &&
    d.getUTCMilliseconds() === 0) {
    return Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate());
  }
  return Date.UTC(d.getFullYear(), d.getMonth(), d.getDate());
}

export function allDayWholeDays(durationMinutes: number): number {
  if (durationMinutes <= 1) {
    return 1;
  }
  return Math.max(1, Math.ceil(durationMinutes / 1440));
}

export function allDayWholeDayMinutes(durationMinutes: number): number {
  return allDayWholeDays(durationMinutes) * 1440;
}

export class TodoItem {
  id: string = '';
  title: string = '';
  startMillis: number = 0;
  durationMinutes: number = 0;
  note: string = '';
  repeat: string = '不重复';
  /** 系统日历的全天事件：首页显示「全天 / N 天」而不是点钟。默认 false 不破旧构造（对齐 Android TodoItem.allDay）。 */
  allDay: boolean = false;

  constructor(id: string, title: string, startMillis: number, durationMinutes: number, note: string, repeat: string,
    allDay: boolean = false) {
    this.id = id;
    this.title = title;
    this.startMillis = startMillis;
    this.durationMinutes = durationMinutes;
    this.note = note;
    this.repeat = repeat;
    this.allDay = allDay;
  }
}

export const REPEAT_LABELS: string[] = ['不重复', '每天', '每周', '每月', '每年'];
export const EXPIRED_LABEL: string = '已过期';
export const TODAY_LABEL: string = '今天';
export const TOMORROW_LABEL: string = '明天';
export const DAY_AFTER_LABEL: string = '后天';

export function pad2(n: number): string {
  return n < 10 ? '0' + n.toString() : n.toString();
}

/** TimeFormat.clock：HH:mm（卡片左边那一列）。 */
export function clock(millis: number): string {
  const d = new Date(millis);
  return pad2(d.getHours()) + ':' + pad2(d.getMinutes());
}

/** TimeFormat.full：yyyy-MM-dd HH:mm（编辑页大字时间）。 */
export function fullTime(millis: number): string {
  const d = new Date(millis);
  return d.getFullYear().toString() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) +
    ' ' + pad2(d.getHours()) + ':' + pad2(d.getMinutes());
}

export function startOfDay(millis: number): number {
  const d = new Date(millis);
  d.setHours(0, 0, 0, 0);
  return d.getTime();
}

/** DayGroups.label：按开始那天的本地日期分组；今天以前→已过期，今天/明天/后天，更远→M 月 d 日。 */
export function dayLabel(startMillis: number, now: number): string {
  const today = new Date(startOfDay(now));
  const date = new Date(startOfDay(startMillis));
  const diff = Math.round((date.getTime() - today.getTime()) / 86400000);
  if (diff < 0) {
    return EXPIRED_LABEL;
  }
  if (diff === 0) {
    return TODAY_LABEL;
  }
  if (diff === 1) {
    return TOMORROW_LABEL;
  }
  if (diff === 2) {
    return DAY_AFTER_LABEL;
  }
  return (date.getMonth() + 1).toString() + ' 月 ' + date.getDate().toString() + ' 日';
}

export function sameDay(a: number, b: number): boolean {
  return startOfDay(a) === startOfDay(b);
}

/** DayGroups.isCollapsed：用户点过的优先；没点过的按默认——「已过期」默认收起，其余展开。 */
export function isGroupCollapsed(label: string, collapsed: string[], expanded: string[]): boolean {
  if (collapsed.indexOf(label) >= 0) {
    return true;
  }
  if (expanded.indexOf(label) >= 0) {
    return false;
  }
  return label === EXPIRED_LABEL;
}

export class TodoRow {
  label: string = '';
  count: number = 0;
  collapsed: boolean = false;
  item: TodoItem | null = null;

  constructor(label: string, count: number, collapsed: boolean, item: TodoItem | null) {
    this.label = label;
    this.count = count;
    this.collapsed = collapsed;
    this.item = item;
  }
}

export class GroupedTodos {
  label: string = '';
  items: TodoItem[] = [];

  constructor(label: string, items: TodoItem[]) {
    this.label = label;
    this.items = items;
  }
}

/** 按开始时间排序后按天分组（对齐 TodoAdapter.buildRows 的组顺序）。 */
export function groupByDay(todos: TodoItem[], now: number): GroupedTodos[] {
  const sorted: TodoItem[] = todos.slice();
  sorted.sort((a: TodoItem, b: TodoItem) => a.startMillis - b.startMillis);
  const groups: GroupedTodos[] = [];
  for (let i = 0; i < sorted.length; i++) {
    const label = dayLabel(sorted[i].startMillis, now);
    let g: GroupedTodos | null = null;
    for (let j = 0; j < groups.length; j++) {
      if (groups[j].label === label) {
        g = groups[j];
        break;
      }
    }
    if (g === null) {
      g = new GroupedTodos(label, []);
      groups.push(g);
    }
    g.items.push(sorted[i]);
  }
  return groups;
}

/** 整条待办自身的时间进度：未开始 0，进行中按已过去/总时长，已结束 1。 */
export function progressFraction(startMillis: number, durationMinutes: number, now: number): number {
  const end = startMillis + durationMinutes * 60000;
  if (now >= end) {
    return 1;
  }
  if (now >= startMillis) {
    const total = Math.max(1, end - startMillis);
    return Math.max(0, Math.min(1, (now - startMillis) / total));
  }
  return 0;
}

/** TodoAdapter.humanize。 */
export function humanize(millis: number): string {
  const minutes = Math.max(1, Math.floor(millis / 60000));
  if (minutes < 60) {
    return minutes.toString() + ' 分钟';
  }
  if (minutes < 24 * 60) {
    const hours = Math.floor(minutes / 60);
    const rest = minutes % 60;
    return rest === 0 ? hours.toString() + ' 小时' : hours.toString() + ' 小时 ' + rest.toString() + ' 分';
  }
  return Math.floor(minutes / (24 * 60)).toString() + ' 天';
}

/** itemProgressLabel（默认 wash 样式下：已结束不显示；进行中/两小时内开始显示）。 */
export function progressLabel(startMillis: number, durationMinutes: number, now: number): string {
  const end = startMillis + durationMinutes * 60000;
  if (now >= end) {
    return '';
  }
  if (now >= startMillis) {
    return '进行中 · 还剩 ' + humanize(end - now);
  }
  const remain = startMillis - now;
  if (remain <= 2 * 60 * 60 * 1000) {
    return '还有 ' + humanize(remain);
  }
  return '';
}

/** 今天那一组：已结束条数 / 今天总条数（按开始日期是今天）。 */
export class DayProgress {
  total: number = 0;
  done: number = 0;

  constructor(total: number, done: number) {
    this.total = total;
    this.done = done;
  }

  ratio(): number {
    return this.total <= 0 ? 0 : Math.max(0, Math.min(1, this.done / this.total));
  }
}

export function todayProgress(todos: TodoItem[], now: number): DayProgress {
  let total = 0;
  let done = 0;
  for (let i = 0; i < todos.length; i++) {
    if (!sameDay(todos[i].startMillis, now)) {
      continue;
    }
    total++;
    if (now >= todos[i].startMillis + todos[i].durationMinutes * 60000) {
      done++;
    }
  }
  return new DayProgress(total, done);
}

/** EditActivity.defaultStart：下一个整点。 */
export function defaultEditStart(now: number): number {
  const d = new Date(now);
  d.setHours(d.getHours() + 1, 0, 0, 0);
  return d.getTime();
}

/** MainActivity.alignedNextHour（快速记一条没认出时间时用，与 defaultEditStart 相同）。 */
export function alignedNextHour(now: number): number {
  return defaultEditStart(now);
}

export function newId(now: number): string {
  return now.toString(36) + Math.random().toString(36).slice(2, 8);
}
