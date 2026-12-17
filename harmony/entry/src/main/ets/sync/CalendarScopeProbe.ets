/**
 * 「系统日历全部待办」范围的平台能力探针（Round 19）。
 *
 * 只做两件真实的事：
 *  1) getAllCalendars()：看本应用按官方 Calendar Kit 能读到哪些日历（文档：created + default calendars of the
 *     current application —— 不是整机所有账号日历）；
 *  2) 试着 createCalendar() 建一本本应用的第二本本地日历（displayName 同步日程），再 getAllCalendars() 看数量，
 *     最后 deleteCalendar() 删掉（探针不留东西）。
 * 不读/不写任何事件；返回值里只有数量、账号类型与错误类别（不含事件标题/正文）。
 */
import { calendarManager } from '@kit.CalendarKit';
import { common } from '@kit.AbilityKit';

export class CalendarScopeProbeResult {
  /** getAllCalendars 是否成功 */
  readOk: boolean = false;
  readError: string = '';
  /** 读到的日历本数 */
  calendarCount: number = 0;
  /** 账号摘要（name/type/displayName），最多前 4 本 */
  accounts: string = '';
  /** 是否成功新建了本应用第二本本地日历 */
  createdOk: boolean = false;
  createError: string = '';
  /** 新建后再 getAllCalendars 的数量（看是否包含新建的） */
  countAfterCreate: number = 0;
  /** 探针日历是否已删除清理 */
  cleaned: boolean = false;
  cleanError: string = '';
}

export async function probeCalendarScope(ctx: common.UIAbilityContext): Promise<CalendarScopeProbeResult> {
  const r = new CalendarScopeProbeResult();
  let mgr: calendarManager.CalendarManager;
  try {
    mgr = calendarManager.getCalendarManager(ctx);
  } catch (e) {
    r.readError = 'manager-error';
    return r;
  }
  try {
    const all = await mgr.getAllCalendars();
    r.readOk = true;
    r.calendarCount = all.length;
    const parts: string[] = [];
    for (let i = 0; i < all.length && i < 4; i++) {
      try {
        const acct = all[i].getAccount();
        let s = acct.name + '/' + acct.type;
        if (acct.displayName !== undefined && acct.displayName.length > 0) {
          s += '/' + acct.displayName;
        }
        parts.push(s);
      } catch (e0) {
        parts.push('account-unreadable');
      }
    }
    r.accounts = parts.join('; ');
  } catch (e) {
    r.readError = 'getAllCalendars-error';
  }

  let created: calendarManager.Calendar | null = null;
  try {
    const acct: calendarManager.CalendarAccount = {
      name: 'bellnote-sync-probe@local',
      type: calendarManager.CalendarType.LOCAL,
      displayName: '同步日程'
    };
    created = await mgr.createCalendar(acct);
    r.createdOk = true;
  } catch (e) {
    r.createError = 'createCalendar-error';
  }
  if (created !== null) {
    try {
      const all2 = await mgr.getAllCalendars();
      r.countAfterCreate = all2.length;
    } catch (e2) {
      r.countAfterCreate = -1;
    }
    try {
      await mgr.deleteCalendar(created);
      r.cleaned = true;
    } catch (e3) {
      r.cleanError = 'deleteCalendar-error';
    }
  } else {
    r.countAfterCreate = r.calendarCount;
  }
  return r;
}

/** 把探针结果拼成给用户看的一句话（不含敏感内容）。 */
export function probeSummaryText(r: CalendarScopeProbeResult): string {
  let s = '';
  if (r.readOk) {
    s += '这次 getAllCalendars 读到 ' + r.calendarCount.toString() + ' 本日历';
    if (r.accounts.length > 0) {
      s += '（' + r.accounts + '）';
    }
    s += '。';
  } else {
    s += '这次 getAllCalendars 失败（' + r.readError + '）。';
  }
  if (r.createdOk) {
    s += '试建本应用第二本本地日历「同步日程」成功，建后 getAllCalendars 读到 ' +
      (r.countAfterCreate >= 0 ? r.countAfterCreate.toString() : '?') + ' 本；' +
      (r.cleaned ? '探测后已删除。' : '探测后删除失败，留下了「同步日程」。');
  } else {
    s += '试建本应用第二本本地日历失败（' + r.createError + '）。';
  }
  return s;
}
