/**
 * 系统日历数据层：对齐 Android 3.22.0 data/CalendarRepository.kt 的「本应用待办」语义。
 * 只使用鸿蒙官方 Calendar Kit（@kit.CalendarKit calendarManager）与运行时权限，
 * 不读写任何非本应用创建/默认的日历。
 */
import { calendarManager } from '@kit.CalendarKit';
import { reminderAgentManager } from '@kit.BackgroundTasksKit';
import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fullTime, TodoItem } from '../model/TodoModel';

const LOG_DOMAIN = 0x0001;
const LOG_TAG = 'BellnoteCal';

const MARKER = '[bellnote]';
const LEGACY_MARKER = '[ntfy-calendar-app]';
const DESCRIPTION_PREFIX = '— 由 Bellnote 创建 ' + MARKER;
const LEGACY_DESCRIPTION_PREFIX = '— 由 ntfy 待办日历创建 ' + LEGACY_MARKER;
const CALENDAR_ACCOUNT_NAME = 'bellnote@local';
const CALENDAR_DISPLAY_NAME = '待办';
const DEFAULT_REMIND_TEXT = '1440,60';
const PREFS_NAME = 'bellnote_harmony';
const BINDINGS_KEY = 'reminderBindings';
const NOTIFY_PREF_KEY = 'notifyAsked';

let cachedCalendar: calendarManager.Calendar | null = null;

class ReminderBinding {
  eventId: string = '';
  ids: number[] = [];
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

async function getDefaultCalendar(ctx: common.UIAbilityContext): Promise<calendarManager.Calendar | null> {
  if (cachedCalendar !== null) {
    return cachedCalendar;
  }
  try {
    const mgr = calendarManager.getCalendarManager(ctx);
    let cal: calendarManager.Calendar;
    try {
      cal = await mgr.getCalendar();
    } catch (e) {
      const account: calendarManager.CalendarAccount = {
        name: CALENDAR_ACCOUNT_NAME,
        type: calendarManager.CalendarType.LOCAL,
        displayName: CALENDAR_DISPLAY_NAME
      };
      cal = await mgr.createCalendar(account);
    }
    cachedCalendar = cal;
    return cal;
  } catch (e) {
    return null;
  }
}

/** Android CalendarRepository.buildDescription：备注 + 换行 + 固定标记。 */
export function buildDescription(note: string): string {
  const t = note.trim();
  if (t.length === 0) {
    return DESCRIPTION_PREFIX;
  }
  return t + '\n\n' + DESCRIPTION_PREFIX;
}

/** Android stripDescription：去掉本应用标记，恢复备注原文。 */
export function stripDescription(description: string | undefined): string {
  if (description === undefined || description === null || description.length === 0) {
    return '';
  }
  let s = description;
  s = s.replace(DESCRIPTION_PREFIX, '');
  s = s.replace(LEGACY_DESCRIPTION_PREFIX, '');
  s = s.replace(MARKER, '');
  s = s.replace(LEGACY_MARKER, '');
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
  if (e.endTime !== undefined && e.startTime !== undefined && e.endTime > e.startTime) {
    const d = Math.round((e.endTime - e.startTime) / 60000);
    return d > 0 ? d : 5;
  }
  return 5;
}

function toTodo(e: calendarManager.Event): TodoItem | null {
  const eid: number | undefined = e.id;
  if (eid === undefined || eid === null) {
    return null;
  }
  if (!isOwnEvent(e.description)) {
    return null;
  }
  const title = e.title === undefined || e.title === null ? '' : e.title;
  const start = e.startTime === undefined || e.startTime === null ? 0 : e.startTime;
  const rr: calendarManager.RecurrenceRule | undefined = e.recurrenceRule;
  const repeat = rr === undefined || rr === null
    ? '不重复' : repeatLabelFromFrequency(rr.recurrenceFrequency);
  return new TodoItem(eid.toString(), title, start, durationOf(e), stripDescription(e.description), repeat);
}

/** 读取本应用写进系统日历的全部待办。Calendar Kit 的 EventFilter 不能按 description 过滤，拉回后自己筛。 */
export async function loadCalendarTodos(ctx: common.UIAbilityContext): Promise<TodoItem[]> {
  const cal = await getDefaultCalendar(ctx);
  if (cal === null) {
    return [];
  }
  try {
    const events = await cal.getEvents();
    hilog.info(LOG_DOMAIN, LOG_TAG, 'getEvents count=%{public}d', events.length);
    const out: TodoItem[] = [];
    for (let i = 0; i < events.length; i++) {
      const ev = events[i];
      const eid: number | undefined = ev.id;
      const idText: string = eid === undefined ? 'undef' : eid.toString();
      const titleText: string = ev.title === undefined ? 'undef' : ev.title;
      const descText: string = ev.description === undefined ? 'undef' : ev.description;
      hilog.info(LOG_DOMAIN, LOG_TAG, 'event id=%{public}s title=%{public}s desc=%{public}s', idText, titleText, descText);
      const t = toTodo(ev);
      if (t !== null) {
        out.push(t);
      }
    }
    out.sort((a: TodoItem, b: TodoItem) => a.startMillis - b.startMillis);
    return out;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'getEvents error=%{public}s', JSON.stringify(e));
    return [];
  }
}

/** 读取提醒设置：与 Android Prefs.remindMinutes 的默认值一致（1440,60）。 */
export async function readRemindMinutes(ctx: common.UIAbilityContext): Promise<number[]> {
  try {
    const p = await preferences.getPreferences(ctx, { name: PREFS_NAME });
    const raw = await p.get('remindMinutes', DEFAULT_REMIND_TEXT) as string;
    const parts = raw.split(',');
    const out: number[] = [];
    for (let i = 0; i < parts.length && out.length < 3; i++) {
      const n = parseInt(parts[i].trim(), 10);
      if (!isNaN(n) && n >= 0) {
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

function buildEvent(item: TodoItem, reminders: number[], id?: number): calendarManager.Event {
  const ev: calendarManager.Event = {
    type: calendarManager.EventType.NORMAL,
    title: item.title,
    description: buildDescription(item.note),
    startTime: item.startMillis,
    endTime: item.startMillis + item.durationMinutes * 60000,
    timeZone: 'Asia/Shanghai',
    reminderTime: reminders
  };
  if (id !== undefined) {
    ev.id = id;
  }
  const freq = frequencyFromRepeat(item.repeat);
  if (freq !== undefined) {
    ev.recurrenceRule = { recurrenceFrequency: freq };
  }
  return ev;
}

// ---------------- 提醒（reminderAgentManager；事件里的 reminderTime 走系统日历通知，本机实测被系统拒绝通知，故改用应用自己的提醒代理） ----------------

async function getPrefs(ctx: common.UIAbilityContext): Promise<preferences.Preferences | null> {
  try {
    return await preferences.getPreferences(ctx, { name: PREFS_NAME });
  } catch (e) {
    return null;
  }
}

async function loadBindings(ctx: common.UIAbilityContext): Promise<ReminderBinding[]> {
  const p = await getPrefs(ctx);
  if (p === null) {
    return [];
  }
  try {
    const raw = await p.get(BINDINGS_KEY, '[]') as string;
    const arr = JSON.parse(raw) as ReminderBinding[];
    return arr === null || arr === undefined ? [] : arr;
  } catch (e) {
    return [];
  }
}

async function saveBindings(ctx: common.UIAbilityContext, list: ReminderBinding[]): Promise<void> {
  const p = await getPrefs(ctx);
  if (p === null) {
    return;
  }
  try {
    await p.put(BINDINGS_KEY, JSON.stringify(list));
    await p.flush();
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'saveBindings error=%{public}s', JSON.stringify(e));
  }
}

function nextFutureOccurrence(target: number, repeat: string, now: number): number {
  const d = new Date(target);
  for (let i = 0; i < 600 && d.getTime() <= now; i++) {
    if (repeat === '每天') {
      d.setDate(d.getDate() + 1);
    } else if (repeat === '每周') {
      d.setDate(d.getDate() + 7);
    } else if (repeat === '每月') {
      d.setMonth(d.getMonth() + 1);
    } else if (repeat === '每年') {
      d.setFullYear(d.getFullYear() + 1);
    } else {
      break;
    }
  }
  return d.getTime();
}

/** 取消某条待办已发布的全部提醒（改期/删除时先做）。 */
export async function cancelEventReminders(ctx: common.UIAbilityContext, eventId: string): Promise<void> {
  const arr = await loadBindings(ctx);
  const rest: ReminderBinding[] = [];
  for (let i = 0; i < arr.length; i++) {
    if (arr[i].eventId === eventId) {
      for (let j = 0; j < arr[i].ids.length; j++) {
        try {
          await reminderAgentManager.cancelReminder(arr[i].ids[j]);
          hilog.info(LOG_DOMAIN, LOG_TAG, 'cancelReminder id=%{public}d', arr[i].ids[j]);
        } catch (e) {
          hilog.error(LOG_DOMAIN, LOG_TAG, 'cancelReminder error=%{public}s', JSON.stringify(e));
        }
      }
    } else {
      rest.push(arr[i]);
    }
  }
  await saveBindings(ctx, rest);
}

/** 按 Android Prefs.remindMinutes 的每个分钟数，给一条待办发布若干提醒；返回是否至少发布了一条。 */
export async function scheduleEventReminders(ctx: common.UIAbilityContext, eventId: string,
  item: TodoItem): Promise<boolean> {
  await cancelEventReminders(ctx, eventId);
  try {
    const valid = await reminderAgentManager.getValidReminders();
    hilog.info(LOG_DOMAIN, LOG_TAG, 'validReminders count=%{public}d', valid.length);
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'getValidReminders error=%{public}s', JSON.stringify(e));
  }
  try {
    if (!(await notificationManager.isNotificationEnabled())) {
      const p = await getPrefs(ctx);
      const asked = p === null ? 'no' : await p.get(NOTIFY_PREF_KEY, 'no') as string;
      if (asked !== 'yes' && p !== null) {
        await p.put(NOTIFY_PREF_KEY, 'yes');
        await p.flush();
        await notificationManager.requestEnableNotification(ctx);
      }
    }
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'requestEnableNotification error=%{public}s', JSON.stringify(e));
  }
  const minutes = await readRemindMinutes(ctx);
  const now = Date.now();
  const ids: number[] = [];
  for (let i = 0; i < minutes.length; i++) {
    let target = item.startMillis - minutes[i] * 60000;
    if (target <= now) {
      if (item.repeat === '不重复') {
        continue;
      }
      target = nextFutureOccurrence(target, item.repeat, now);
    }
    if (target <= now) {
      continue;
    }
    const d = new Date(target);
    const req: reminderAgentManager.ReminderRequestCalendar = {
      reminderType: reminderAgentManager.ReminderType.REMINDER_TYPE_CALENDAR,
      dateTime: {
        year: d.getFullYear(), month: d.getMonth() + 1, day: d.getDate(),
        hour: d.getHours(), minute: d.getMinutes(), second: 0
      },
      title: item.title,
      content: item.note.length > 0 ? item.note : fullTime(item.startMillis),
      notificationId: 11000 + i,
      wantAgent: { pkgName: 'com.azure.bellnote', abilityName: 'EntryAbility' }
    };
    if (item.repeat === '每天') {
      req.daysOfWeek = [1, 2, 3, 4, 5, 6, 7];
    } else if (item.repeat === '每周') {
      req.daysOfWeek = [((d.getDay() + 6) % 7) + 1];
    } else if (item.repeat === '每月') {
      req.repeatMonths = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12];
      req.repeatDays = [d.getDate()];
    } else if (item.repeat === '每年') {
      req.repeatMonths = [d.getMonth() + 1];
      req.repeatDays = [d.getDate()];
    }
    try {
      const rid = await reminderAgentManager.publishReminder(req);
      ids.push(rid);
      hilog.info(LOG_DOMAIN, LOG_TAG, 'publishReminder id=%{public}d event=%{public}s at=%{public}s',
        rid, eventId, fullTime(target));
    } catch (e) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'publishReminder error=%{public}s', JSON.stringify(e));
    }
  }
  if (ids.length > 0) {
    const arr = await loadBindings(ctx);
    const b = new ReminderBinding();
    b.eventId = eventId;
    b.ids = ids;
    arr.push(b);
    await saveBindings(ctx, arr);
  }
  return ids.length > 0;
}

/** 新建待办到系统日历；返回事件 id 字符串，失败返回 ''。 */
export async function addCalendarTodo(ctx: common.UIAbilityContext, item: TodoItem): Promise<string> {
  const cal = await getDefaultCalendar(ctx);
  if (cal === null) {
    return '';
  }
  try {
    const reminders = await readRemindMinutes(ctx);
    const id = await cal.addEvent(buildEvent(item, reminders));
    hilog.info(LOG_DOMAIN, LOG_TAG, 'addEvent id=%{public}d', id);
    return id.toString();
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'addEvent error=%{public}s', JSON.stringify(e));
    return '';
  }
}

/** 更新系统日历里的一条待办；失败返回 false。 */
export async function updateCalendarTodo(ctx: common.UIAbilityContext, id: string, item: TodoItem): Promise<boolean> {
  const cal = await getDefaultCalendar(ctx);
  if (cal === null) {
    return false;
  }
  const numId = parseInt(id, 10);
  if (isNaN(numId)) {
    return false;
  }
  try {
    const reminders = await readRemindMinutes(ctx);
    await cal.updateEvent(buildEvent(item, reminders, numId));
    hilog.info(LOG_DOMAIN, LOG_TAG, 'updateEvent id=%{public}d', numId);
    return true;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'updateEvent error=%{public}s', JSON.stringify(e));
    return false;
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
