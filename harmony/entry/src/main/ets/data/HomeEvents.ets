/**
 * 首页「全部可访问日历」的纯逻辑（对齐 Android 3.22.3 data/HomeEvents.kt）：
 * managed（own ∪ 已纳入，账本里有 eventId 的活跃项，不受时间范围限制）∪ 范围内全部可访问日历事件。
 * 不碰日历、不写盘；Python 镜像脚本 harmony/scripts/home_events_logic_check.py 对照同一套规则。
 */
import { TodoItem, clock } from '../model/TodoModel';

/**
 * 并集：managed 优先，再并入范围内全部可访问日历事件；按 id 去重，按 startMillis 升序。
 * 同 id 时保留 managed 那条（它带账本口径的 repeat / allDay，不允许被范围外的版本覆盖）。
 */
export function mergeHome(managed: TodoItem[], visible: TodoItem[]): TodoItem[] {
  const byId: Map<string, TodoItem> = new Map<string, TodoItem>();
  for (let i = 0; i < managed.length; i++) {
    if (!byId.has(managed[i].id)) {
      byId.set(managed[i].id, managed[i]);
    }
  }
  for (let i = 0; i < visible.length; i++) {
    if (!byId.has(visible[i].id)) {
      byId.set(visible[i].id, visible[i]);
    }
  }
  const out: TodoItem[] = Array.from(byId.values());
  out.sort((a: TodoItem, b: TodoItem) => a.startMillis - b.startMillis);
  return out;
}

/**
 * 账本里有 eventId 的活跃项逐个回读后与 own 合并（对齐 Android CalendarRepository.mergeManaged）：
 * own 优先；非正数 / 非数字的 eventId 不当账本项去读；取不到（不在 loadedById 里）只跳过那一条；
 * 按 startMillis 升序。读失败由调用方在调用前整轮判失败（不能当空）。
 */
export function mergeManaged(own: TodoItem[], ledgerEventIds: Set<string>,
  loadedById: Map<string, TodoItem>): TodoItem[] {
  const byId: Map<string, TodoItem> = new Map<string, TodoItem>();
  for (let i = 0; i < own.length; i++) {
    if (!byId.has(own[i].id)) {
      byId.set(own[i].id, own[i]);
    }
  }
  ledgerEventIds.forEach((id: string) => {
    if (byId.has(id)) {
      return;
    }
    const n = Number(id);
    if (!Number.isFinite(n) || n <= 0) {
      return;
    }
    const item = loadedById.get(id);
    if (item !== undefined) {
      byId.set(item.id, item);
    }
  });
  const out: TodoItem[] = Array.from(byId.values());
  out.sort((a: TodoItem, b: TodoItem) => a.startMillis - b.startMillis);
  return out;
}

/**
 * 「全部日程」的一条事件 → 首页卡片用的 TodoItem（保留 repeat / allDay）。
 * 时长取整分钟、不足 1 分钟也算 1 分钟（对齐 Android HomeEvents.fromEventInfo）。
 */
export function fromEventInfo(id: string, title: string, startMillis: number, endMillis: number,
  note: string, repeat: string, allDay: boolean): TodoItem {
  const raw = Math.floor((endMillis - startMillis) / 60000);
  const minutes = raw < 1 ? 1 : raw;
  return new TodoItem(id, title, startMillis, minutes, note, repeat, allDay);
}

/** 首页时间列：全天事件写「全天」，定时事件仍写 HH:mm。 */
export function timeText(item: TodoItem): string {
  return item.allDay ? '全天' : clock(item.startMillis);
}

/** 首页时长文字：全天事件写「N 天」，定时事件仍写「N 分」；重复后缀两边都保留。 */
export function durationText(item: TodoItem): string {
  const base = item.allDay ? allDayDays(item.durationMinutes).toString() + ' 天'
    : item.durationMinutes.toString() + ' 分';
  const repeatSuffix = (item.repeat === '不重复' || item.repeat.length === 0) ? '' : ' · ' + item.repeat;
  return base + repeatSuffix;
}

/** 全天事件天数：不足一天也算 1 天。 */
export function allDayDays(durationMinutes: number): number {
  const d = durationMinutes < 0 ? 0 : durationMinutes;
  const days = Math.floor((d + 1439) / 1440);
  return days < 1 ? 1 : days;
}
