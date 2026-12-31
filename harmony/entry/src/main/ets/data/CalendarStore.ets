/**
 * 系统日历数据层：对齐 Android 3.22.0 data/CalendarRepository.kt 的「本应用待办」语义。
 * 只使用鸿蒙官方 Calendar Kit（@kit.CalendarKit calendarManager）与运行时权限，
 * 不读写任何非本应用创建/默认的日历。
 */
import { calendarManager } from '@kit.CalendarKit';
import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TodoItem, allDayUtcStart, allDayWholeDayMinutes } from '../model/TodoModel';
import { activeLedgerEventIds } from './TodoLedger';
import { fromEventInfo, mergeHome, mergeManaged } from './HomeEvents';
import {
  PendingReplace,
  PendingLoadResult,
  parsePendingRaw,
  pendingReconcileList,
  commitPendingRemoval,
  commitPendingAppend
} from './PendingReplaceModel';

const LOG_DOMAIN = 0x0001;
const LOG_TAG = 'BellnoteCal';

const MARKER = '[bellnote]';
const LEGACY_MARKER = '[ntfy-calendar-app]';
const DESCRIPTION_PREFIX = '— 由 Bellnote 创建 ' + MARKER;
const LEGACY_DESCRIPTION_PREFIX = '— 由 ntfy 待办日历创建 ' + LEGACY_MARKER;
const CALENDAR_ACCOUNT_NAME = 'bellnote@local';
const CALENDAR_DISPLAY_NAME = '待办';
const DEFAULT_REMIND_TEXT = '1440,60';
const REMIND_LIST_KEY = 'remind_list';
const PREFS_NAME = 'bellnote_harmony';
/** 目标日历（新待办写到哪本日历）；与安卓 Prefs.KEY_CALENDAR_ID 同名。 */
const TARGET_CALENDAR_KEY = 'calendar_id';
const FAR_FUTURE_MILLIS = 4102444800000; // 2100-01-01

let cachedCalendar: calendarManager.Calendar | null = null;

/** 原始事件读取结果：ok=false 表示「读取失败」，不能把它当成「真没有待办」。 */
class EventsResult {
  ok: boolean = false;
  events: calendarManager.Event[] = [];

  constructor(ok: boolean, events: calendarManager.Event[]) {
    this.ok = ok;
    this.events = events;
  }
}

/** 映射后的待办读取结果（给页面用）。 */
export class CalendarLoadResult {
  ok: boolean = false;
  items: TodoItem[] = [];

  constructor(ok: boolean, items: TodoItem[]) {
    this.ok = ok;
    this.items = items;
  }
}

const PENDING_KEY = 'pendingReplace';

/** 只读查看「重建清重复」pending 的结果：ok=false 表示读/解析失败；count 是待收尾条数。 */
export class CalendarPendingStatus {
  ok: boolean = true;
  count: number = 0;
}

/**
 * 只读查看 pendingReplace 条数（**不收尾、不删事件**）。
 * 后台对账不能走 reconcilePending（那可能删旧事件），改用这个：有 pending 或读不出来 → 调用方 fail-closed。
 * 注意与 loadPending 不同：解析/读取失败返回 ok=false，不当作空数组。
 */
export async function calendarPendingStatus(ctx: common.UIAbilityContext): Promise<CalendarPendingStatus> {
  const out = new CalendarPendingStatus();
  try {
    const p = await preferences.getPreferences(ctx, { name: PREFS_NAME });
    const raw = await p.get(PENDING_KEY, '[]') as string;
    if (raw === undefined || raw === null || raw.length === 0) {
      out.ok = true;
      out.count = 0;
      return out;
    }
    const arr = JSON.parse(raw) as PendingReplace[];
    if (!Array.isArray(arr)) {
      out.ok = false;
      out.count = -1;
      return out;
    }
    out.ok = true;
    out.count = arr.length;
    return out;
  } catch (e) {
    out.ok = false;
    out.count = -1;
    return out;
  }
}

/**
 * 读取 pendingReplace 三态结果：ok=false 表示偏好读取/解析失败，**不能当空列表**。
 * 读失败时调用方一律不写回（见 PendingReplaceModel 的 commit 函数），保留旧记录下次再收尾。
 */
async function loadPending(ctx: common.UIAbilityContext): Promise<PendingLoadResult> {
  try {
    const p = await preferences.getPreferences(ctx, { name: PREFS_NAME });
    const raw = await p.get(PENDING_KEY, '[]') as string;
    return parsePendingRaw(raw);
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'loadPending read failed err=%{public}s', JSON.stringify(e));
    return new PendingLoadResult(false, []);
  }
}

async function savePending(ctx: common.UIAbilityContext, list: PendingReplace[]): Promise<boolean> {
  try {
    const p = await preferences.getPreferences(ctx, { name: PREFS_NAME });
    await p.put(PENDING_KEY, JSON.stringify(list));
    await p.flush();
    return true;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'savePending error=%{public}s', JSON.stringify(e));
    return false;
  }
}

/**
 * 收尾成功后移除一条 pending：读失败不写回（保留原 pending 记录），save 失败返回 false。
 * 调用方只关心「是否已清掉」，失败不抛错，下次 reconcilePending 会再收尾。
 */
async function removePending(ctx: common.UIAbilityContext, newIdentifier: string): Promise<boolean> {
  const loaded = await loadPending(ctx);
  const saved = await commitPendingRemoval(loaded, newIdentifier,
    (list: PendingReplace[]): Promise<boolean> => savePending(ctx, list));
  if (!loaded.ok) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'removePending skipped: pending read failed');
  }
  return saved;
}

/** 申请日历读写权限（用户拒绝返回 false）。 */
export async function ensureCalendarAccess(ctx: common.UIAbilityContext): Promise<boolean> {
  try {
    const mgr = abilityAccessCtrl.createAtManager();
    const perms: Permissions[] = ['ohos.permission.READ_CALENDAR', 'ohos.permission.WRITE_CALENDAR'];
    const result = await mgr.requestPermissionsFromUser(ctx, perms);
    if (result.authResults.length < 2) {
      return false;
    }
    return result.authResults[0] === 0 && result.authResults[1] === 0;
  } catch (e) {
    return false;
  }
}

/**
 * 只查不弹框：日历读写权限是否都已授予（对齐 Android Permissions.hasCalendar）。
 * 对账页用它决定显示「读不到日历 / 先给日历读写权限，再回来对账」而不是去申请。
 */
export async function hasCalendarAccess(ctx: common.UIAbilityContext): Promise<boolean> {
  try {
    const at = abilityAccessCtrl.createAtManager();
    const info = await bundleManager.getBundleInfoForSelf(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
    const tokenId = info.appInfo.accessTokenId;
    const read = await at.checkAccessToken(tokenId, 'ohos.permission.READ_CALENDAR');
    const write = await at.checkAccessToken(tokenId, 'ohos.permission.WRITE_CALENDAR');
    return read === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED &&
      write === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
  } catch (e) {
    return false;
  }
}

async function getDefaultCalendar(ctx: common.UIAbilityContext): Promise<calendarManager.Calendar | null> {
  if (cachedCalendar !== null) {
    return cachedCalendar;
  }
  try {
    const mgr = calendarManager.getCalendarManager(ctx);
    try {
      const cal = await mgr.getCalendar();
      cachedCalendar = cal;
      return cal;
    } catch (e) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'getCalendar error=%{public}s', JSON.stringify(e));
      // 取默认日历失败时先看已有日历；只有 getAllCalendars 明确成功且为空才新建，避免把瞬时读失败变成新建/切库
      const all = await mgr.getAllCalendars();
      if (all.length > 0) {
        cachedCalendar = all[0];
        return all[0];
      }
      const account: calendarManager.CalendarAccount = {
        name: CALENDAR_ACCOUNT_NAME,
        type: calendarManager.CalendarType.LOCAL,
        displayName: CALENDAR_DISPLAY_NAME
      };
      const created = await mgr.createCalendar(account);
      cachedCalendar = created;
      return created;
    }
  } catch (e2) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'getDefaultCalendar error=%{public}s', JSON.stringify(e2));
    return null;
  }
}

/**
 * 目标日历偏好三态：ok=false 是读取失败/值不合法（必须 fail-closed，不能静默当没选）；
 * ok=true 且 id=0 才是「没选过」（此时新待办用默认日历）。
 */
class TargetCalendarPrefState {
  ok: boolean = false;
  id: number = 0;
}

async function readTargetCalendarState(ctx: common.UIAbilityContext): Promise<TargetCalendarPrefState> {
  const out = new TargetCalendarPrefState();
  try {
    const p = await preferences.getPreferences(ctx, { name: PREFS_NAME });
    const v = await p.get(TARGET_CALENDAR_KEY, 0);
    if (typeof v === 'number' && Number.isFinite(v) && Math.floor(v) === v) {
      out.ok = true;
      out.id = v > 0 ? v : 0; // 0（或旧值 -1）= 没设置；其它负数/非法值在下面按不合法处理
      if (v < 0 && v !== -1) {
        out.ok = false;
      }
      return out;
    }
    if (typeof v === 'string' && v.length > 0) {
      const n = Number(v);
      if (Number.isFinite(n) && n >= 0 && Math.floor(n) === n) {
        out.ok = true;
        out.id = n;
        return out;
      }
    }
    out.ok = false;
    return out;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'readTargetCalendarState failed');
    out.ok = false;
    return out;
  }
}

/** 目标日历 id（导出给测试）：-1 表示读取失败或值不合法；0 表示没设置。 */
export async function getTargetCalendarId(ctx: common.UIAbilityContext): Promise<number> {
  const st = await readTargetCalendarState(ctx);
  return st.ok ? st.id : -1;
}

/** 保存目标日历（设置里选中时调用）。返回是否写盘成功。 */
export async function setTargetCalendar(ctx: common.UIAbilityContext, id: number): Promise<boolean> {
  if (!Number.isFinite(id) || id <= 0) {
    return false;
  }
  try {
    const p = await preferences.getPreferences(ctx, { name: PREFS_NAME });
    await p.put(TARGET_CALENDAR_KEY, id);
    await p.flush();
    return true;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'setTargetCalendar error=%{public}s', JSON.stringify(e));
    return false;
  }
}

/** 新建用的目标日历解析结果：ok=false 时调用方必须如实失败，不许回落到默认日历硬写。 */
class TargetCalendarResolution {
  ok: boolean = false;
  cal: calendarManager.Calendar | null = null;
  reason: string = '';
}

/**
 * 新建待办写到哪本日历：没设置过（读盘正常且 id=0）→ 默认日历；
 * 读盘失败/值不合法/getAllCalendars 失败/选中的日历已不存在 → ok=false（如实失败，避免悄悄写到错日历）。
 */
async function resolveTargetCalendar(ctx: common.UIAbilityContext): Promise<TargetCalendarResolution> {
  const out = new TargetCalendarResolution();
  const st = await readTargetCalendarState(ctx);
  if (!st.ok) {
    out.reason = 'target-pref-unreadable';
    return out;
  }
  if (st.id > 0) {
    let all: calendarManager.Calendar[] = [];
    try {
      const mgr = calendarManager.getCalendarManager(ctx);
      all = await mgr.getAllCalendars();
    } catch (e) {
      out.reason = 'target-calendar-list-failed';
      return out;
    }
    for (let i = 0; i < all.length; i++) {
      if (all[i].id === st.id) {
        out.ok = true;
        out.cal = all[i];
        return out;
      }
    }
    out.reason = 'target-calendar-missing';
    return out;
  }
  const def = await getDefaultCalendar(ctx);
  if (def === null) {
    out.reason = 'no-default-calendar';
    return out;
  }
  out.ok = true;
  out.cal = def;
  return out;
}

/** Android CalendarRepository.buildDescription：备注 + 换行 + 固定标记。 */
export function buildDescription(note: string): string {
  const t = note.trim();
  if (t.length === 0) {
    return DESCRIPTION_PREFIX;
  }
  return t + '\n\n' + DESCRIPTION_PREFIX;
}

/** Android stripDescription：只剥掉末尾的固定标记后缀，备注正文中出现的同名字样不改。 */
export function stripDescription(description: string | undefined): string {
  if (description === undefined || description === null || description.length === 0) {
    return '';
  }
  let s = description;
  if (s.endsWith(DESCRIPTION_PREFIX)) {
    s = s.slice(0, s.length - DESCRIPTION_PREFIX.length);
  } else if (s.endsWith(LEGACY_DESCRIPTION_PREFIX)) {
    s = s.slice(0, s.length - LEGACY_DESCRIPTION_PREFIX.length);
  } else if (s.endsWith(MARKER)) {
    s = s.slice(0, s.length - MARKER.length);
  } else if (s.endsWith(LEGACY_MARKER)) {
    s = s.slice(0, s.length - LEGACY_MARKER.length);
  }
  return s.trim();
}

/** 是否本应用写入的待办事件（description 里带标记；与 Android queryOwnEvents 一样两者都认）。 */
function isOwnEvent(description: string | undefined): boolean {
  if (description === undefined || description === null) {
    return false;
  }
  return description.indexOf(MARKER) >= 0 || description.indexOf(LEGACY_MARKER) >= 0;
}

function repeatLabelFromFrequency(freq: calendarManager.RecurrenceFrequency | undefined): string {
  if (freq === undefined) {
    return '不重复';
  }
  switch (freq) {
    case calendarManager.RecurrenceFrequency.DAILY:
      return '每天';
    case calendarManager.RecurrenceFrequency.WEEKLY:
      return '每周';
    case calendarManager.RecurrenceFrequency.MONTHLY:
      return '每月';
    case calendarManager.RecurrenceFrequency.YEARLY:
      return '每年';
    default:
      return '不重复';
  }
}

function frequencyFromRepeat(repeat: string): calendarManager.RecurrenceFrequency | undefined {
  if (repeat === '每天') {
    return calendarManager.RecurrenceFrequency.DAILY;
  }
  if (repeat === '每周') {
    return calendarManager.RecurrenceFrequency.WEEKLY;
  }
  if (repeat === '每月') {
    return calendarManager.RecurrenceFrequency.MONTHLY;
  }
  if (repeat === '每年') {
    return calendarManager.RecurrenceFrequency.YEARLY;
  }
  return undefined;
}

function durationOf(e: calendarManager.Event): number {
  // 与「全部日程」/纳入管理的时长口径统一（对齐安卓 HomeEvents.fromEventInfo 与 toSpec）：
  // 向下取整分钟；endTime 缺失（或 endTime <= startTime）与 adopt 的 endMillis=start 兜底一致，至少 1 分钟。
  // 不能四舍五入、不能固定 5 分钟，否则 90 秒 / 缺 endTime 的事件纳入后会被对账误报「不一致」并改写原件。
  if (e.endTime !== undefined && e.endTime !== null && e.startTime !== undefined && e.startTime !== null &&
    e.endTime > e.startTime) {
    const d = Math.floor((e.endTime - e.startTime) / 60000);
    return d > 0 ? d : 1;
  }
  return 1;
}

function toTodo(e: calendarManager.Event): TodoItem | null {
  const eid: number | undefined = e.id;
  if (eid === undefined || eid === null) {
    return null;
  }
  if (!isOwnEvent(e.description)) {
    return null;
  }
  return toTodoFromEvent(e);
}

/** 原始日历事件 → TodoItem（带 allDay / repeat / 时长）；缺 id 返回 null。own 事件与账本回读事件共用。 */
function toTodoFromEvent(e: calendarManager.Event): TodoItem | null {
  const eid: number | undefined = e.id;
  if (eid === undefined || eid === null) {
    return null;
  }
  const title = e.title === undefined || e.title === null ? '' : e.title;
  const start = e.startTime === undefined || e.startTime === null ? 0 : e.startTime;
  const rr: calendarManager.RecurrenceRule | undefined = e.recurrenceRule;
  const freq: calendarManager.RecurrenceFrequency | undefined = rr === undefined || rr === null
    ? undefined : rr.recurrenceFrequency;
  hilog.info(LOG_DOMAIN, LOG_TAG, 'event id=%{public}d freq=%{public}d', eid,
    freq === undefined ? -1 : freq);
  const allDay = e.isAllDay === true;
  const rawDuration = durationOf(e);
  return new TodoItem(eid.toString(), title, allDay ? allDayUtcStart(start) : start,
    allDay ? allDayWholeDayMinutes(rawDuration) : rawDuration, stripDescription(e.description),
    repeatLabelFromFrequency(freq), allDay);
}

/**
 * 读取本应用写进系统日历的原始事件。
 * getEvents() 默认字段不含 recurrenceRule，必须显式传 eventKey；
 * 第一参不能是 undefined（实测 401），所以传覆盖全部时间段的 EventFilter。
 * 带 eventKey 的读取失败时**不降级**成默认字段（否则会把重复规则误判成不重复）→ 直接 ok=false。
 */
async function loadOwnEvents(ctx: common.UIAbilityContext): Promise<EventsResult> {
  // 2027-01-01 管理日历（3.22.4）：own = 本应用能访问的**全部日历**里带 [bellnote] 标记的事件，
  // 不再只读默认日历（目标日历可选后，新待办可能写在本应用的第二本日历里）。
  // 有一本日历读失败就整轮 ok=false，绝不把它当成「没有」。
  const keys: (keyof calendarManager.Event)[] = [
    'id', 'type', 'title', 'startTime', 'endTime', 'isAllDay', 'description', 'timeZone', 'reminderTime',
    'recurrenceRule', 'identifier'
  ];
  try {
    const def = await getDefaultCalendar(ctx);
    if (def === null) {
      return new EventsResult(false, []);
    }
    const mgr = calendarManager.getCalendarManager(ctx);
    const cals = await mgr.getAllCalendars();
    const filter = calendarManager.EventFilter.filterByTime(0, FAR_FUTURE_MILLIS);
    const out: calendarManager.Event[] = [];
    const seen: Set<number> = new Set<number>();
    for (let c = 0; c < cals.length; c++) {
      let all: calendarManager.Event[] = [];
      try {
        all = await cals[c].getEvents(filter, keys);
      } catch (eOne) {
        cachedCalendar = null;
        hilog.error(LOG_DOMAIN, LOG_TAG, 'loadOwnEvents calendar getEvents error=%{public}s',
          JSON.stringify(eOne));
        return new EventsResult(false, []);
      }
      for (let i = 0; i < all.length; i++) {
        const eid: number | undefined = all[i].id;
        if (isOwnEvent(all[i].description)) {
          if (eid !== undefined && eid !== null) {
            if (seen.has(eid)) {
              continue;
            }
            seen.add(eid);
          }
          out.push(all[i]);
        }
      }
    }
    hilog.info(LOG_DOMAIN, LOG_TAG, 'getEvents count=%{public}d calendars=%{public}d', out.length, cals.length);
    return new EventsResult(true, out);
  } catch (e) {
    cachedCalendar = null;
    hilog.error(LOG_DOMAIN, LOG_TAG, 'loadOwnEvents error=%{public}s', JSON.stringify(e));
    return new EventsResult(false, []);
  }
}

/**
 * 把上次没做完的「重建清重复」pending 收尾：新事件已在（按 identifier 认）而旧事件还在 → 删旧；
 * 新事件不在 → 旧事件原样保留、清掉 pending；旧事件已不在 → 只清 pending。读失败就下次再试。
 */
async function reconcilePending(ctx: common.UIAbilityContext): Promise<void> {
  const loaded = await loadPending(ctx);
  // 读失败 → 放弃本轮：不删事件、不写 pending，等下次读取成功再收尾（不能把读失败当空）
  const pend = pendingReconcileList(loaded);
  if (pend === null) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'reconcilePending skipped: pending read failed');
    return;
  }
  if (pend.length === 0) {
    return;
  }
  const r = await loadOwnEvents(ctx);
  if (!r.ok) {
    return;
  }
  const remain: PendingReplace[] = [];
  for (let i = 0; i < pend.length; i++) {
    const p = pend[i];
    let newExists = false;
    let oldExists = false;
    for (let j = 0; j < r.events.length; j++) {
      const e = r.events[j];
      if (e.identifier === p.newIdentifier) {
        newExists = true;
      }
      if (e.id === p.oldId) {
        oldExists = true;
      }
    }
    if (!newExists || !oldExists) {
      // 没建出来（旧保留）/ 已完成（旧不在了）
      continue;
    }
    const deleted = await deleteAccessibleEvent(ctx, p.oldId.toString());
    if (deleted) {
      hilog.info(LOG_DOMAIN, LOG_TAG, 'pending reconcile deleted old id=%{public}d', p.oldId);
    } else {
      remain.push(p);
    }
  }
  await savePending(ctx, remain);
}

/** 读取本应用写进系统日历的全部待办（ok=false 表示读取失败）。 */
export async function loadCalendarTodos(ctx: common.UIAbilityContext): Promise<CalendarLoadResult> {
  await reconcilePending(ctx);
  const r = await loadOwnEvents(ctx);
  if (!r.ok) {
    return new CalendarLoadResult(false, []);
  }
  const out: TodoItem[] = [];
  for (let i = 0; i < r.events.length; i++) {
    const t = toTodo(r.events[i]);
    if (t !== null) {
      out.push(t);
    }
  }
  out.sort((a: TodoItem, b: TodoItem) => a.startMillis - b.startMillis);
  return new CalendarLoadResult(true, out);
}

/** 在一本可访问日历里按 eventId 回读到的 TodoItem 列表；任何一本读失败 → ok=false。 */
class AccessibleEventsByIdResult {
  ok: boolean = false;
  items: TodoItem[] = [];
}

/**
 * 按 eventId 在本应用可访问的全部日历里回读事件（账本里「已纳入管理」的项用）。
 * 单本日历 getEvents 抛错不跳过（跳过会把已纳入项当「没有」）→ 整轮 ok=false。
 */
async function loadAccessibleEventsByIds(ctx: common.UIAbilityContext,
  ids: number[]): Promise<AccessibleEventsByIdResult> {
  const res = new AccessibleEventsByIdResult();
  if (ids.length === 0) {
    res.ok = true;
    return res;
  }
  try {
    const mgr = calendarManager.getCalendarManager(ctx);
    const cals = await mgr.getAllCalendars();
    const keys: (keyof calendarManager.Event)[] = [
      'id', 'title', 'startTime', 'endTime', 'isAllDay', 'description', 'recurrenceRule', 'identifier'
    ];
    for (let c = 0; c < cals.length; c++) {
      let evs: calendarManager.Event[] = [];
      try {
        evs = await cals[c].getEvents(calendarManager.EventFilter.filterById(ids), keys);
      } catch (eOne) {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'loadAccessibleEventsByIds getEvents error=%{public}s',
          JSON.stringify(eOne));
        return new AccessibleEventsByIdResult();
      }
      for (let i = 0; i < evs.length; i++) {
        const t = toTodoFromEvent(evs[i]);
        if (t !== null) {
          res.items.push(t);
        }
      }
    }
    res.ok = true;
    return res;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'loadAccessibleEventsByIds error=%{public}s', JSON.stringify(e));
    return new AccessibleEventsByIdResult();
  }
}

/**
 * 「Bellnote 管理的待办」= 本应用默认日历里 [bellnote] 事件（own，不限时间）∪ 账本里活跃的已纳入项
 * （有 eventId，按 id 在本应用可访问日历里回读，不限时间）。对齐 Android queryManagedEvents。
 * 只读，不改任何日历事件；任何一步读取失败 → ok=false（不能当空）。
 */
export async function loadManagedCalendarTodos(ctx: common.UIAbilityContext,
  ledgerEventIds: Set<string>, skipPendingSettle: boolean = false): Promise<CalendarLoadResult> {
  // 后台只读对账传 skipPendingSettle=true：不在这里删旧事件/收尾 pending（调用方会先只读检查 pending 并 fail-closed）
  if (!skipPendingSettle) {
    await reconcilePending(ctx);
  }
  const ownR = await loadOwnEvents(ctx);
  if (!ownR.ok) {
    return new CalendarLoadResult(false, []);
  }
  const own: TodoItem[] = [];
  const ownIds: Set<string> = new Set<string>();
  for (let i = 0; i < ownR.events.length; i++) {
    const t = toTodo(ownR.events[i]);
    if (t !== null) {
      own.push(t);
      ownIds.add(t.id);
    }
  }
  const toLoad: number[] = [];
  const requested: Set<string> = new Set<string>();
  ledgerEventIds.forEach((id: string) => {
    if (ownIds.has(id) || requested.has(id)) {
      return;
    }
    const n = Number(id);
    if (!Number.isFinite(n) || n <= 0 || Math.floor(n) !== n) {
      return;
    }
    requested.add(id);
    toLoad.push(n);
  });
  const byIdR = await loadAccessibleEventsByIds(ctx, toLoad);
  if (!byIdR.ok) {
    return new CalendarLoadResult(false, []);
  }
  const loadedById: Map<string, TodoItem> = new Map<string, TodoItem>();
  for (let i = 0; i < byIdR.items.length; i++) {
    loadedById.set(byIdR.items[i].id, byIdR.items[i]);
  }
  return new CalendarLoadResult(true, mergeManaged(own, ledgerEventIds, loadedById));
}

/**
 * 首页组合读取（对齐 Android CalendarRepository.queryHomeEvents）：
 * managed（own ∪ 已纳入，**不受时间范围限制**）∪ [fromMillis, toMillis] 范围内全部可访问日历事件；
 * 按 id 去重（managed 优先）、按 startMillis 升序。
 * 账本读不出 / 任一读取失败 → ok=false（调用方保留旧列表并提示，不能当空）。
 * 对账仍走 loadManagedCalendarTodos，不要用这个方法（免得范围外的可见事件污染对账口径）。
 */
export async function loadHomeCalendarTodos(ctx: common.UIAbilityContext, fromMillis: number,
  toMillis: number): Promise<CalendarLoadResult> {
  const ids = await activeLedgerEventIds(ctx);
  if (ids === null) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'loadHomeCalendarTodos ledger read failed');
    return new CalendarLoadResult(false, []);
  }
  const managed = await loadManagedCalendarTodos(ctx, ids);
  if (!managed.ok) {
    return new CalendarLoadResult(false, []);
  }
  const visR = await loadAllCalendarEvents(ctx, fromMillis, toMillis);
  if (!visR.ok) {
    return new CalendarLoadResult(false, []);
  }
  const visible: TodoItem[] = [];
  for (let i = 0; i < visR.items.length; i++) {
    const it = visR.items[i];
    visible.push(fromEventInfo(it.id, it.title, it.startMillis, it.endMillis, it.note, it.repeat, it.allDay));
  }
  return new CalendarLoadResult(true, mergeHome(managed.items, visible));
}

/** 读取提醒设置：与 Android Prefs.remindMinutes 的默认值一致（1440,60）。 */
export async function readRemindMinutes(ctx: common.UIAbilityContext): Promise<number[]> {
  try {
    const p = await preferences.getPreferences(ctx, { name: PREFS_NAME });
    const raw = await p.get(REMIND_LIST_KEY, DEFAULT_REMIND_TEXT) as string;
    // Android Prefs.setRemindMinutes 写的是逗号分隔；读取时还认全角逗号/中文顿号/空格，>0、去重、最多 3 条
    const parts = raw.split(/[,，、\s]+/);
    const out: number[] = [];
    for (let i = 0; i < parts.length && out.length < 3; i++) {
      const n = parseInt(parts[i].trim(), 10);
      if (!isNaN(n) && n > 0 && out.indexOf(n) < 0) {
        out.push(n);
      }
    }
    if (out.length === 0) {
      out.push(1440);
      out.push(60);
    }
    return out;
  } catch (e) {
    return [1440, 60];
  }
}

function buildEvent(item: TodoItem, reminders: number[], id?: number, identifier?: string,
  allDayOverride?: boolean): calendarManager.Event {
  const startTime = item.allDay ? allDayUtcStart(item.startMillis) : item.startMillis;
  const durationMinutes = item.allDay ? allDayWholeDayMinutes(item.durationMinutes) : item.durationMinutes;
  const ev: calendarManager.Event = {
    type: calendarManager.EventType.NORMAL,
    title: item.title,
    description: buildDescription(item.note),
    startTime: startTime,
    endTime: startTime + durationMinutes * 60000,
    reminderTime: reminders
  };
  // 全天属性：编辑已有全天事件时由调用方传原值（界面没有全天开关，不能把它改丢）；
  // 新建/补齐时用 item.allDay（来自账本或编辑状态）。
  ev.isAllDay = allDayOverride === undefined ? item.allDay : allDayOverride;
  if (id !== undefined) {
    ev.id = id;
  }
  if (identifier !== undefined && identifier.length > 0) {
    ev.identifier = identifier;
  }
  const freq = frequencyFromRepeat(item.repeat);
  if (freq !== undefined) {
    ev.recurrenceRule = { recurrenceFrequency: freq };
  }
  return ev;
}

/**
 * 新建待办到系统日历；返回事件 id 字符串，失败返回 ''。
 * identifier 只给「旧 Preferences 迁移」用：同一条旧记录（同一 identifier）重试时认出已写过的那个事件，不重复建；
 * **普通新建不去重**（同标题同时间的两条不同待办都合法，对齐 Android insertEvent 的“同标题+同时间”查重有账本排除）。
 */
export async function addCalendarTodo(ctx: common.UIAbilityContext, item: TodoItem,
  identifier?: string): Promise<string> {
  // 3.22.4：新建写到设置里选中的目标日历（本应用可访问日历之一）；没选过用默认日历。
  // 目标日历读不出来/列表读不出来/选中的日历已不存在 → 如实失败（不悄悄写到默认日历）。
  const target = await resolveTargetCalendar(ctx);
  if (!target.ok || target.cal === null) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'addCalendarTodo target unavailable reason=%{public}s', target.reason);
    return '';
  }
  const cal = target.cal;
  try {
    if (identifier !== undefined && identifier.length > 0) {
      const check = await loadOwnEvents(ctx);
      if (!check.ok) {
        return '';
      }
      for (let i = 0; i < check.events.length; i++) {
        const candidate = check.events[i];
        const existingId: number | undefined = candidate.id;
        if (candidate.identifier === identifier && existingId !== undefined) {
          hilog.info(LOG_DOMAIN, LOG_TAG, 'reuse migrated event id=%{public}d', existingId);
          return existingId.toString();
        }
      }
    }
    const reminders = await readRemindMinutes(ctx);
    const id = await cal.addEvent(buildEvent(item, reminders, undefined, identifier));
    hilog.info(LOG_DOMAIN, LOG_TAG, 'addEvent id=%{public}d', id);
    return id.toString();
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'addEvent error=%{public}s', JSON.stringify(e));
    return '';
  }
}

/**
 * 更新系统日历里的一条待办；成功返回事件 id（一般为原 id，必要时重建得到新 id），失败返回 ''。
 * 实测 updateEvent 不带 recurrenceRule 清不掉旧重复：核对仍重复时**先 add 新事件、成功后再 delete 旧事件**，
 * 新事件建不出来就保留旧事件并返回失败（不会先删后建丢数据）。核对读失败也返回失败，不能当已清除。
 */
export const CAL_WRITE_OK = 0;
export const CAL_WRITE_FAILED = 1;
/** updateEvent 已经返回成功，但后面核对「重复是否真的清掉」的读取失败 / 旧事件是否删掉没核实。 */
export const CAL_WRITE_UNVERIFIED = 2;

/** 更新日历的结果：区分「没写进去」和「写进去了但核对读失败」——调用方不能再把后者当没写。 */
export class CalendarWriteResult {
  status: number = CAL_WRITE_FAILED;
  eventId: string = '';

  constructor(status: number, eventId: string) {
    this.status = status;
    this.eventId = eventId;
  }

  written(): boolean {
    return this.status === CAL_WRITE_OK || this.status === CAL_WRITE_UNVERIFIED;
  }
}

/** 在一本指定日历里按 eventId 读事件：ok=false 是读取失败，found=false 才是真的没有。 */
class EventLookupResult {
  ok: boolean = false;
  found: boolean = false;
  event: calendarManager.Event | null = null;
}

async function findEventInCalendar(cal: calendarManager.Calendar, numId: number): Promise<EventLookupResult> {
  const out = new EventLookupResult();
  try {
    const keys: (keyof calendarManager.Event)[] = [
      'id', 'title', 'startTime', 'endTime', 'isAllDay', 'description',
      'recurrenceRule', 'identifier'
    ];
    const evs = await cal.getEvents(calendarManager.EventFilter.filterById([numId]), keys);
    out.ok = true;
    for (let i = 0; i < evs.length; i++) {
      if (evs[i].id === numId) {
        out.found = true;
        out.event = evs[i];
        break;
      }
    }
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'findEventInCalendar error id=%{public}d err=%{public}s', numId,
      JSON.stringify(e));
  }
  return out;
}

/** 按 eventId 在本应用全部可访问日历里找事件和它所属的日历（ok=false 是读取失败）。 */
class EventCalendarLocation {
  ok: boolean = false;
  found: boolean = false;
  cal: calendarManager.Calendar | null = null;
  event: calendarManager.Event | null = null;
}

async function locateEventCalendar(ctx: common.UIAbilityContext, numId: number): Promise<EventCalendarLocation> {
  const out = new EventCalendarLocation();
  try {
    const mgr = calendarManager.getCalendarManager(ctx);
    const cals = await mgr.getAllCalendars();
    for (let c = 0; c < cals.length; c++) {
      const f = await findEventInCalendar(cals[c], numId);
      if (!f.ok) {
        return out;
      }
      if (f.found) {
        out.ok = true;
        out.found = true;
        out.cal = cals[c];
        out.event = f.event;
        return out;
      }
    }
    out.ok = true;
    return out;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'locateEventCalendar error id=%{public}d err=%{public}s', numId,
      JSON.stringify(e));
    return out;
  }
}

export async function updateCalendarTodo(ctx: common.UIAbilityContext, id: string, item: TodoItem,
  identifier?: string): Promise<CalendarWriteResult> {
  const numId = parseInt(id, 10);
  if (isNaN(numId)) {
    return new CalendarWriteResult(CAL_WRITE_FAILED, '');
  }
  // 3.22.4：按事件自己所在的日历更新（不再固定默认日历；本应用可访问的每本日历都管），
  // 不复制、不换日历；找不到/读不出就如实失败。
  const loc = await locateEventCalendar(ctx, numId);
  if (!loc.ok || !loc.found || loc.cal === null) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'updateEvent target not found or unreadable id=%{public}d', numId);
    return new CalendarWriteResult(CAL_WRITE_FAILED, '');
  }
  const cal = loc.cal;
  const prevAllDay = loc.event !== null && loc.event.isAllDay === true;
  // 全天属性只升不降：原事件是全天、或账本/对账修复算出 item.allDay=true，都保持/升级为全天；
  // 不让旧账本的 false 把日历全天事件改回定时（对账修复值由 repairAllDayForCalendar 决定）。
  const keepAllDay = prevAllDay || item.allDay;
  let reminders: number[] = [];
  try {
    reminders = await readRemindMinutes(ctx);
    await cal.updateEvent(buildEvent(item, reminders, numId, undefined, keepAllDay));
    hilog.info(LOG_DOMAIN, LOG_TAG, 'updateEvent id=%{public}d', numId);
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'updateEvent error=%{public}s', JSON.stringify(e));
    return new CalendarWriteResult(CAL_WRITE_FAILED, '');
  }
  // 到这里 updateEvent 已经返回成功：之后任何核对失败都不能再说「没写进去」。
  if (item.repeat !== '不重复') {
    return new CalendarWriteResult(CAL_WRITE_OK, id);
  }
  const after = await findEventInCalendar(cal, numId);
  if (!after.ok) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'verify after update failed id=%{public}d', numId);
    return new CalendarWriteResult(CAL_WRITE_UNVERIFIED, id);
  }
  if (!after.found) {
    // updateEvent 说写成功了，核对却读不到这条：写入已发生、后续状态读不清
    return new CalendarWriteResult(CAL_WRITE_UNVERIFIED, id);
  }
  const stillRepeating = after.event !== null && after.event.recurrenceRule !== undefined &&
    after.event.recurrenceRule !== null;
  if (!stillRepeating) {
    return new CalendarWriteResult(CAL_WRITE_OK, id);
  }
  // 先把「旧 id + 新事件专属 identifier」持久化成 pending，再建新、再删旧；
  // 任何一步崩溃/失败，下次 loadCalendarTodos 的 reconcilePending 按 identifier 收尾，保证最后只有一份。
  // identifier 由上层（TodoOps 的 update pending）传进来，收尾时才能按同一个 identifier 回填账本 eventId。
  const newIdentifier = identifier !== undefined && identifier.length > 0
    ? identifier : 'bellnote-replace-' + numId + '-' + Date.now();
  const loadedPending = await loadPending(ctx);
  // 读失败不写回：旧的 pending 记录原样保留；这里不建新、不删旧，更新已发生但核对未通过。
  const pendingSaved = await commitPendingAppend(loadedPending, numId, newIdentifier,
    (list: PendingReplace[]): Promise<boolean> => savePending(ctx, list));
  if (!pendingSaved) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'pending append skipped: read or save failed old=%{public}d', numId);
    return new CalendarWriteResult(CAL_WRITE_UNVERIFIED, id);
  }
  let newId = 0;
  try {
    newId = await cal.addEvent(buildEvent(item, reminders, undefined, newIdentifier, keepAllDay));
    hilog.info(LOG_DOMAIN, LOG_TAG, 'recreated event new=%{public}d for old=%{public}d', newId, numId);
  } catch (eAdd) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'recreate add failed old=%{public}d error=%{public}s', numId,
      JSON.stringify(eAdd));
    await removePending(ctx, newIdentifier);
    // 旧事件内容已经改成新的了，只是重复没清掉 → 已写入但没核对通过
    return new CalendarWriteResult(CAL_WRITE_UNVERIFIED, id);
  }
  try {
    await cal.deleteEvent(numId);
    await removePending(ctx, newIdentifier);
    hilog.info(LOG_DOMAIN, LOG_TAG, 'deleted old repeating event id=%{public}d', numId);
    return new CalendarWriteResult(CAL_WRITE_OK, newId.toString());
  } catch (eDel) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'delete old after recreate failed old=%{public}d error=%{public}s', numId,
      JSON.stringify(eDel));
    // 删除抛错不一定真没删：重读核对旧事件是否还在
    const r2 = await findEventInCalendar(cal, numId);
    let oldStill = true;
    if (r2.ok) {
      oldStill = r2.found;
    }
    if (r2.ok && !oldStill) {
      await removePending(ctx, newIdentifier);
      return new CalendarWriteResult(CAL_WRITE_OK, newId.toString());
    }
    // 旧还在（或读不清）：pending 留着，紧接着 Index 重新 load 时的 reconcile 会再删；新事件已建好
    return new CalendarWriteResult(CAL_WRITE_UNVERIFIED, newId.toString());
  }
}

/** 把 CalendarStore 自己的「重建清重复」pending 先收尾（loadCalendarTodos 里也会做）。 */
export async function settleCalendarPending(ctx: common.UIAbilityContext): Promise<void> {
  await reconcilePending(ctx);
}

/** 按 id / 稳定 identifier 找本应用的一条日历待办（找不到时 found=false；读取失败时 ok=false）。 */
export class OwnTodoLookup {
  ok: boolean = false;
  found: boolean = false;
  todo: TodoItem | null = null;
}

export async function findOwnTodoById(ctx: common.UIAbilityContext, id: string): Promise<OwnTodoLookup> {
  const r = await loadOwnEvents(ctx);
  const out = new OwnTodoLookup();
  if (!r.ok) {
    return out;
  }
  out.ok = true;
  for (let i = 0; i < r.events.length; i++) {
    const eid: number | undefined = r.events[i].id;
    if (eid !== undefined && eid.toString() === id) {
      const t = toTodo(r.events[i]);
      if (t !== null) {
        out.found = true;
        out.todo = t;
      }
      break;
    }
  }
  return out;
}

export async function findOwnTodoByIdentifier(ctx: common.UIAbilityContext,
  identifier: string): Promise<OwnTodoLookup> {
  const r = await loadOwnEvents(ctx);
  const out = new OwnTodoLookup();
  if (!r.ok) {
    return out;
  }
  out.ok = true;
  if (identifier.length === 0) {
    return out;
  }
  for (let i = 0; i < r.events.length; i++) {
    if (r.events[i].identifier === identifier) {
      const t = toTodo(r.events[i]);
      if (t !== null) {
        out.found = true;
        out.todo = t;
      }
      break;
    }
  }
  return out;
}

/** 事件是否还存在（按 id 查原始事件，不限本应用标记；accessible=true 时查全部可访问日历）。 */
export class CalendarExistsResult {
  ok: boolean = false;
  exists: boolean = false;
}

export async function calendarEventExists(ctx: common.UIAbilityContext, id: string,
  accessible: boolean): Promise<CalendarExistsResult> {
  const out = new CalendarExistsResult();
  const numId = parseInt(id, 10);
  if (isNaN(numId)) {
    return out;
  }
  try {
    const keys: (keyof calendarManager.Event)[] = ['id'];
    const filter = calendarManager.EventFilter.filterByTime(0, FAR_FUTURE_MILLIS);
    let cals: calendarManager.Calendar[] = [];
    if (accessible) {
      const mgr = calendarManager.getCalendarManager(ctx);
      cals = await mgr.getAllCalendars();
    } else {
      const cal = await getDefaultCalendar(ctx);
      if (cal === null) {
        return out;
      }
      cals.push(cal);
    }
    for (let c = 0; c < cals.length; c++) {
      const evs = await cals[c].getEvents(filter, keys);
      for (let i = 0; i < evs.length; i++) {
        if (evs[i].id === numId) {
          out.ok = true;
          out.exists = true;
          return out;
        }
      }
    }
    out.ok = true;
    out.exists = false;
    return out;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'calendarEventExists error=%{public}s', JSON.stringify(e));
    return out;
  }
}

/** 从系统日历删除一条待办（提醒随事件一起删）；失败返回 false。 */
export async function deleteCalendarTodo(ctx: common.UIAbilityContext, id: string): Promise<boolean> {
  const cal = await getDefaultCalendar(ctx);
  if (cal === null) {
    return false;
  }
  const numId = parseInt(id, 10);
  if (isNaN(numId)) {
    return false;
  }
  try {
    await cal.deleteEvent(numId);
    hilog.info(LOG_DOMAIN, LOG_TAG, 'deleteEvent id=%{public}d', numId);
    return true;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'deleteEvent error=%{public}s', JSON.stringify(e));
    return false;
  }
}

/** 「全部日程」列表的一条事件（对齐 Android CalendarRepository.EventInfo，多了 repeat 便于编辑回填）。 */
export class AllEventInfo {
  id: string = '';
  title: string = '';
  startMillis: number = 0;
  endMillis: number = 0;
  calendarName: string = '';
  isOwn: boolean = false;
  allDay: boolean = false;
  note: string = '';
  /** 从重复规则读出的重复文案（首页卡片显示用，默认不重复，不破旧构造）——对齐 Android EventInfo.repeat。 */
  repeat: string = '不重复';
}

export class AllEventsLoadResult {
  ok: boolean = false;
  items: AllEventInfo[] = [];

  constructor(ok: boolean, items: AllEventInfo[]) {
    this.ok = ok;
    this.items = items;
  }
}

/**
 * 「全部日程」：读本应用可访问的全部日历（Harmony CalendarKit 的 getAllCalendars 只含本应用默认/自建日历，
 * 读不到其它账号/别家日历——平台差异，页面 summary 用诚实措辞，不写“来自手机所有日历”）。
 * 时间段 [fromMillis, toMillis] 内开始的事件；只读（不改）。任何一次读失败 → ok=false。
 */
export async function loadAllCalendarEvents(ctx: common.UIAbilityContext, fromMillis: number,
  toMillis: number): Promise<AllEventsLoadResult> {
  try {
    const mgr = calendarManager.getCalendarManager(ctx);
    const cals = await mgr.getAllCalendars();
    const keys: (keyof calendarManager.Event)[] = [
      'id', 'type', 'title', 'startTime', 'endTime', 'isAllDay', 'description', 'timeZone', 'location',
      'attendee', 'reminderTime', 'recurrenceRule', 'identifier'
    ];
    const out: AllEventInfo[] = [];
    for (let c = 0; c < cals.length; c++) {
      const cal = cals[c];
      let calName = '';
      try {
        const acc = cal.getAccount();
        calName = acc.displayName !== undefined && acc.displayName !== null && acc.displayName.length > 0
          ? acc.displayName : acc.name;
      } catch (eAcc) {
        calName = '';
      }
      const filter = calendarManager.EventFilter.filterByTime(fromMillis, toMillis);
      let evs: calendarManager.Event[] = [];
      try {
        evs = await cal.getEvents(filter, keys);
      } catch (eOne) {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'loadAllCalendarEvents getEvents error=%{public}s', JSON.stringify(eOne));
        return new AllEventsLoadResult(false, []);
      }
      for (let i = 0; i < evs.length; i++) {
        const e = evs[i];
        const eid: number | undefined = e.id;
        if (eid === undefined || eid === null) {
          continue;
        }
        const it = new AllEventInfo();
        it.id = eid.toString();
        it.title = e.title === undefined || e.title === null ? '' : e.title;
        const rawStart = e.startTime === undefined || e.startTime === null ? 0 : e.startTime;
        it.startMillis = e.isAllDay === true ? allDayUtcStart(rawStart) : rawStart;
        it.endMillis = e.endTime === undefined || e.endTime === null ? it.startMillis : e.endTime;
        it.calendarName = calName;
        it.isOwn = isOwnEvent(e.description);
        it.allDay = e.isAllDay === true;
        it.note = stripDescription(e.description);
        const rr: calendarManager.RecurrenceRule | undefined = e.recurrenceRule;
        const freq: calendarManager.RecurrenceFrequency | undefined =
          rr === undefined || rr === null ? undefined : rr.recurrenceFrequency;
        it.repeat = repeatLabelFromFrequency(freq);
        out.push(it);
      }
    }
    out.sort((a: AllEventInfo, b: AllEventInfo) => a.startMillis - b.startMillis);
    hilog.info(LOG_DOMAIN, LOG_TAG, 'loadAllCalendarEvents count=%{public}d calendars=%{public}d', out.length, cals.length);
    return new AllEventsLoadResult(true, out);
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'loadAllCalendarEvents error=%{public}s', JSON.stringify(e));
    return new AllEventsLoadResult(false, []);
  }
}

/** 「全部日程」里删除任意一个本应用可访问日历的事件（按 id 找日历，不限定默认日历）。 */
export async function deleteAccessibleEvent(ctx: common.UIAbilityContext, id: string): Promise<boolean> {
  const numId = parseInt(id, 10);
  if (isNaN(numId)) {
    return false;
  }
  try {
    const mgr = calendarManager.getCalendarManager(ctx);
    const cals = await mgr.getAllCalendars();
    for (let i = 0; i < cals.length; i++) {
      try {
        await cals[i].deleteEvent(numId);
        hilog.info(LOG_DOMAIN, LOG_TAG, 'deleteAccessibleEvent id=%{public}d', numId);
        return true;
      } catch (eOne) {
        // 不是这本日历的事件，继续下一本
      }
    }
    return false;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'deleteAccessibleEvent error=%{public}s', JSON.stringify(e));
    return false;
  }
}

// ---------------- 设置「目标日历 / 创建本地日历」用（Round 41） ----------------

export class CalendarListResult {
  ok: boolean = false;
  labels: string[] = [];
  ids: number[] = [];
  /** 设置里当前显示/生效的目标日历 id（优先保存的 calendar_id，其次默认日历，再其次第一本）。 */
  selectedId: number = -1;
  /** false = 目标日历设置读不出来，或保存的目标日历已不在列表里（设置页要如实提示重选）。 */
  targetOk: boolean = true;
}

/** 列出本应用可访问的日历（CalendarKit getAllCalendars：本应用默认/自建），并给出当前选中的目标日历。 */
export async function listAccessibleCalendars(ctx: common.UIAbilityContext): Promise<CalendarListResult> {
  const res = new CalendarListResult();
  try {
    const mgr = calendarManager.getCalendarManager(ctx);
    const all = await mgr.getAllCalendars();
    for (let i = 0; i < all.length; i++) {
      res.ids.push(all[i].id);
      try {
        const acc = all[i].getAccount();
        const dn = acc.displayName !== undefined && acc.displayName !== null && acc.displayName.length > 0
          ? acc.displayName : acc.name;
        const nm = acc.name !== undefined && acc.name !== null ? acc.name : '';
        res.labels.push((nm.length > 0 && nm !== dn) ? dn + '（' + nm + '）' : dn);
      } catch (e0) {
        res.labels.push('（未知日历）');
      }
    }
    const st = await readTargetCalendarState(ctx);
    if (!st.ok) {
      res.targetOk = false;
      res.selectedId = -1;
    } else if (st.id > 0) {
      if (res.ids.indexOf(st.id) >= 0) {
        res.selectedId = st.id;
      } else {
        res.targetOk = false;
        res.selectedId = -1;
      }
    } else {
      try {
        const def = await mgr.getCalendar();
        if (res.ids.indexOf(def.id) >= 0) {
          res.selectedId = def.id;
        }
      } catch (eDef) {
        // 没有默认日历：落到第一本
      }
      if (res.selectedId < 0 && res.ids.length > 0) {
        res.selectedId = res.ids[0];
      }
    }
    res.ok = true;
  } catch (e) {
    res.ok = false;
  }
  return res;
}

export class CreateLocalCalendarResult {
  ok: boolean = false;
  existed: boolean = false;
  created: boolean = false;
  message: string = '';
}

/**
 * 设置「创建本地日历」：已有本应用本地日历「待办」就不再建；否则 createCalendar({name:'bellnote-local@local', type:LOCAL, displayName:'待办'})。
 * 与安卓一致：建好后（或已存在时）把它设为目标日历（写 calendar_id），新待办写到这本。
 */
export async function createLocalTodoCalendar(ctx: common.UIAbilityContext): Promise<CreateLocalCalendarResult> {
  const r = new CreateLocalCalendarResult();
  if (!(await hasCalendarAccess(ctx))) {
    r.message = '先给日历权限，再点一次';
    return r;
  }
  try {
    const mgr = calendarManager.getCalendarManager(ctx);
    const all = await mgr.getAllCalendars();
    for (let i = 0; i < all.length; i++) {
      try {
        const acc = all[i].getAccount();
        if (acc.displayName === '待办' && acc.type === calendarManager.CalendarType.LOCAL) {
          r.ok = true;
          r.existed = true;
          const saved = await setTargetCalendar(ctx, all[i].id);
          r.message = saved ? '本地日历「待办」已经有了，已设为目标日历' : '本地日历「待办」已经有了，设为目标日历没存上';
          return r;
        }
      } catch (e0) {
      }
    }
    const account: calendarManager.CalendarAccount = {
      name: 'bellnote-local@local',
      type: calendarManager.CalendarType.LOCAL,
      displayName: '待办'
    };
    const created = await mgr.createCalendar(account);
    r.ok = true;
    r.created = true;
    const saved = await setTargetCalendar(ctx, created.id);
    r.message = saved ? '已创建本地日历「待办」并设为目标日历' : '已创建本地日历「待办」，但设为目标日历没存上';
    return r;
  } catch (e) {
    r.ok = false;
    r.message = '创建失败（系统拒绝了）：可装个支持本地日历的日历 App 再试';
    return r;
  }
}

/** Round 41 测试清理用：删除本应用创建的「待办」本地日历（名字 + local + 我们的账号名）。正式交付前不走 UI。 */
export async function deleteLocalTodoCalendarForTest(ctx: common.UIAbilityContext): Promise<boolean> {
  try {
    const mgr = calendarManager.getCalendarManager(ctx);
    const all = await mgr.getAllCalendars();
    let deleted = false;
    for (let i = 0; i < all.length; i++) {
      try {
        const acc = all[i].getAccount();
        if (acc.displayName === '待办' && acc.type === calendarManager.CalendarType.LOCAL &&
          acc.name === 'bellnote-local@local') {
          await mgr.deleteCalendar(all[i]);
          deleted = true;
        }
      } catch (e0) {
      }
    }
    if (deleted) {
      cachedCalendar = null;
    }
    return deleted;
  } catch (e) {
    return false;
  }
}
