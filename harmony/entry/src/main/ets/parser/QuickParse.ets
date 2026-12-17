/**
 * 首页「一句话记一条」本地解析：Android 3.22.0 parser/QuickParse.kt 的 ArkTS 移植。
 * 认时间不调模型/不联网；认不出返回 null，调用方把原文当标题并打开编辑页让人确认。
 */
import { PARSED_DEFAULT_DURATION_MINUTES } from '../model/TodoModel';

export class QuickResult {
  title: string = '';
  startMillis: number = 0;
  durationMinutes: number = PARSED_DEFAULT_DURATION_MINUTES;

  constructor(title: string, startMillis: number, durationMinutes: number) {
    this.title = title;
    this.startMillis = startMillis;
    this.durationMinutes = durationMinutes;
  }
}

class DayWord {
  plusDays: number = 0;
  period: string = '';

  constructor(plusDays: number, period: string) {
    this.plusDays = plusDays;
    this.period = period;
  }
}

class TimePoint {
  hour: number = 0;
  minute: number = 0;
  start: number = 0;
  end: number = 0;
  prefix: string = '';

  constructor(hour: number, minute: number, start: number, end: number, prefix: string) {
    this.hour = hour;
    this.minute = minute;
    this.start = start;
    this.end = end;
    this.prefix = prefix;
  }
}

const DAY_WORDS: string[] = ['大后天', '后天', '明天', '明日', '明早', '明晚', '今天', '今日', '今晚', '今早'];

function dayWordOf(word: string): DayWord {
  if (word === '大后天') {
    return new DayWord(3, '');
  }
  if (word === '后天') {
    return new DayWord(2, '');
  }
  if (word === '明天' || word === '明日') {
    return new DayWord(1, '');
  }
  if (word === '明早') {
    return new DayWord(1, '早上');
  }
  if (word === '明晚') {
    return new DayWord(1, '晚上');
  }
  if (word === '今天' || word === '今日') {
    return new DayWord(0, '');
  }
  if (word === '今晚') {
    return new DayWord(0, '晚上');
  }
  if (word === '今早') {
    return new DayWord(0, '早上');
  }
  return new DayWord(0, '');
}

const WEEKDAY = /(这|本|下)?(?:周|星期|礼拜)([一二三四五六日天])/;
const MONTH_DAY = /(?:(\d{1,2})\s*月\s*)?(\d{1,2})\s*[日号]/;
const DURATION = /(\d+(?:\.\d+)?)\s*(?:个)?\s*(小时|钟头)|(\d{1,3})\s*分钟/;
const RELATIVE = /(\d{1,2}|半)\s*(?:个)?\s*(小时|钟头|分钟)\s*(?:之?后|以后)/;
const TIME_TOKEN = /(上午|早上|早晨|凌晨|中午|下午|傍晚|晚上|夜里|晚)?\s*(\d{1,2})\s*[:：点时]\s*(半|\d{1,2})?\s*分?/;
const RANGE_SEPARATOR = /^(到|至|~|～|-|—|－|–)$/;
const DEADLINE_BEFORE = /(?:截止|截至|最晚|限)\s*(?:到|至)?\s*$/;
const DEADLINE_AFTER = /^[\s，,、]*(?:之前|以前|之内|以内|之后|以后|为止|前|后)/;
const TITLE_NOISE: string[] = ['提醒我', '记得', '帮我', '给我', '我要', '需要', '安排'];
const LEADING_BULLET = /^[\s·•‧∙\-—*]+/;
const LEADING_LABEL = /^(?:群|系统|重要)?(?:通知|公告|提醒)\s*[：:]\s*/;

function cnDigit(c: string): number {
  if (c === '零' || c === '〇') {
    return 0;
  }
  if (c === '一') {
    return 1;
  }
  if (c === '二' || c === '两') {
    return 2;
  }
  if (c === '三') {
    return 3;
  }
  if (c === '四') {
    return 4;
  }
  if (c === '五') {
    return 5;
  }
  if (c === '六') {
    return 6;
  }
  if (c === '七') {
    return 7;
  }
  if (c === '八') {
    return 8;
  }
  if (c === '九') {
    return 9;
  }
  return -1;
}

/** 中文读数 → 数字：五、十、十五、二十五、五十、五十九；认不出返回 -1。 */
export function cnToInt(raw: string): number {
  const text = raw.trim();
  if (text.length === 0) {
    return -1;
  }
  if (text.length === 1) {
    return text === '十' ? 10 : cnDigit(text.charAt(0));
  }
  const ten = text.indexOf('十');
  if (ten < 0) {
    let value = 0;
    for (let i = 0; i < text.length; i++) {
      const d = cnDigit(text.charAt(i));
      if (d < 0) {
        return -1;
      }
      value = value * 10 + d;
    }
    return value;
  }
  const tens = ten === 0 ? 1 : cnDigit(text.substring(0, ten).charAt(0));
  if (tens < 0) {
    return -1;
  }
  let ones = 0;
  if (ten !== text.length - 1) {
    if (text.substring(ten + 1).length !== 1) {
      ones = 0;
    } else {
      ones = cnDigit(text.charAt(text.length - 1));
      if (ones < 0) {
        return -1;
      }
    }
  }
  return tens * 10 + ones;
}

function normalizeNumbers(input: string): string {
  let out = input.replace(/[零〇一二两三四五六七八九十]{1,3}(?=\s*[点时])/g, (m: string): string => {
    const v = cnToInt(m);
    return v < 0 ? m : v.toString();
  });
  out = out.replace(
    /([点时])(\s*)([零〇一二两三四五六七八九十]{1,3})(?=\s*(?:分|到|至|~|～|-|—|－|–|$|[，,。；;、]))/g,
    (m: string, p1: string, p2: string, p3: string): string => {
      const v = cnToInt(p3);
      return v < 0 ? m : p1 + p2 + v.toString();
    });
  return out;
}

function minuteOf(raw: string): number {
  if (raw === '半') {
    return 30;
  }
  if (raw.length > 0) {
    const v = parseInt(raw, 10);
    return isNaN(v) ? 0 : v;
  }
  return 0;
}

function to24(prefix: string, hour: number): number {
  if (prefix.length === 0) {
    return hour;
  }
  if (prefix === '中午') {
    return hour >= 1 && hour <= 5 ? hour + 12 : 12;
  }
  if (prefix === '下午' || prefix === '傍晚' || prefix === '晚上' || prefix === '夜里' || prefix === '晚') {
    return hour >= 0 && hour <= 11 ? hour + 12 : hour;
  }
  if (prefix === '凌晨') {
    return hour === 12 ? 0 : hour;
  }
  return hour;
}

function isCjk(code: number): boolean {
  return code >= 0x4e00 && code <= 0x9fff;
}

function trimChars(s: string, chars: string): string {
  let a = 0;
  let b = s.length;
  while (a < b && chars.indexOf(s.charAt(a)) >= 0) {
    a++;
  }
  while (b > a && chars.indexOf(s.charAt(b - 1)) >= 0) {
    b--;
  }
  return s.substring(a, b);
}

function cleanTitle(rest: string, raw: string): string | null {
  let text = rest.replace(LEADING_BULLET, '');
  text = text.replace(LEADING_LABEL, '');
  for (let i = 0; i < TITLE_NOISE.length; i++) {
    text = text.split(TITLE_NOISE[i]).join(' ');
  }
  text = text.replace(/\s+/g, ' ');
  // 合并中文之间、以及中文标点前的空格（不用后行断言，手工扫）
  let out = '';
  for (let i = 0; i < text.length; i++) {
    const ch = text.charAt(i);
    if (ch === ' ') {
      const prev = i > 0 ? text.charCodeAt(i - 1) : 0;
      const next = i + 1 < text.length ? text.charCodeAt(i + 1) : 0;
      const nextCh = i + 1 < text.length ? text.charAt(i + 1) : '';
      if (isCjk(prev) && isCjk(next)) {
        continue;
      }
      if ('，。、；：！？,.;:'.indexOf(nextCh) >= 0) {
        continue;
      }
      if (out.length === 0) {
        continue;
      }
    }
    out += ch;
  }
  out = trimChars(out.trim(), '，,。.、；;：: 的');
  if (out.length === 0) {
    return null;
  }
  return out.length > 40 ? out.substring(0, 40) : out;
}

export function quickParse(input: string, now: number): QuickResult | null {
  const raw = input.trim();
  if (raw.length === 0) {
    return null;
  }
  let rest = normalizeNumbers(raw);

  // 「2 小时后」这种相对说法，必须先于时长判断
  const rel = RELATIVE.exec(rest);
  if (rel !== null) {
    const value = rel[1] === '半' ? 0.5 : parseFloat(rel[1]);
    if (!isNaN(value)) {
      const unit = rel[2];
      const minutes = (unit.startsWith('小时') || unit === '钟头') ? Math.trunc(value * 60) : Math.trunc(value);
      const title = cleanTitle(rest.substring(0, rel.index) + rest.substring(rel.index + rel[0].length), raw);
      if (title === null) {
        return null;
      }
      return new QuickResult(title, now + minutes * 60000, PARSED_DEFAULT_DURATION_MINUTES);
    }
  }

  let duration = PARSED_DEFAULT_DURATION_MINUTES;
  const dur = DURATION.exec(rest);
  if (dur !== null) {
    const hours = parseFloat(dur[1]);
    const minutes = parseInt(dur[3], 10);
    if (!isNaN(hours)) {
      duration = Math.trunc(hours * 60);
    } else if (!isNaN(minutes)) {
      duration = minutes;
    }
    duration = Math.max(5, Math.min(24 * 60, duration));
    rest = rest.substring(0, dur.index) + rest.substring(dur.index + dur[0].length);
  }

  const nowDate = new Date(now);
  let date: Date | null = null;
  let dateExplicit = false;
  let todayExplicit = false;

  const wd = WEEKDAY.exec(rest);
  if (wd !== null) {
    const prefix = wd[1] ?? '';
    const ch = wd[2];
    let target = 0;
    if (ch === '一') {
      target = 1;
    } else if (ch === '二') {
      target = 2;
    } else if (ch === '三') {
      target = 3;
    } else if (ch === '四') {
      target = 4;
    } else if (ch === '五') {
      target = 5;
    } else if (ch === '六') {
      target = 6;
    }
    const cand = new Date(nowDate.getFullYear(), nowDate.getMonth(), nowDate.getDate());
    while (cand.getDay() !== target) {
      cand.setDate(cand.getDate() + 1);
    }
    if (prefix === '下') {
      cand.setDate(cand.getDate() + 7);
    }
    date = cand;
    dateExplicit = true;
    rest = rest.substring(0, wd.index) + rest.substring(wd.index + wd[0].length);
  } else {
    const md = MONTH_DAY.exec(rest);
    if (md !== null) {
      const month = md[1] !== undefined ? parseInt(md[1], 10) : nowDate.getMonth() + 1;
      const day = parseInt(md[2], 10);
      if (!isNaN(day) && day >= 1 && day <= 31) {
        const m = Math.max(1, Math.min(12, month));
        const cand = new Date(nowDate.getFullYear(), m - 1, day);
        if (cand.getMonth() === m - 1 && cand.getDate() === day) {
          date = cand;
          dateExplicit = true;
          rest = rest.substring(0, md.index) + rest.substring(md.index + md[0].length);
        }
      }
    }
    if (date === null) {
      for (let i = 0; i < DAY_WORDS.length; i++) {
        const word = DAY_WORDS[i];
        if (rest.indexOf(word) >= 0) {
          const dw = dayWordOf(word);
          const d = new Date(nowDate.getFullYear(), nowDate.getMonth(), nowDate.getDate());
          d.setDate(d.getDate() + dw.plusDays);
          date = d;
          dateExplicit = true;
          todayExplicit = dw.plusDays === 0;
          rest = rest.split(word).join(dw.period.length === 0 ? ' ' : ' ' + dw.period + ' ');
          break;
        }
      }
    }
  }

  if (date !== null) {
    const md2 = MONTH_DAY.exec(rest);
    if (md2 !== null) {
      rest = rest.substring(0, md2.index) + rest.substring(md2.index + md2[0].length);
    }
  }

  const times: TimePoint[] = [];
  const tok = new RegExp(TIME_TOKEN.source, 'g');
  let tm: RegExpExecArray | null = tok.exec(rest);
  while (tm !== null) {
    const rawHour = parseInt(tm[2], 10);
    const minute = minuteOf(tm[3] ?? '');
    if (!isNaN(rawHour) && minute >= 0 && minute <= 59) {
      const prefix = tm[1] ?? '';
      times.push(new TimePoint(to24(prefix, rawHour), minute, tm.index, tm.index + tm[0].length, prefix));
    }
    if (tm[0].length === 0) {
      tok.lastIndex++;
    }
    tm = tok.exec(rest);
  }
  if (times.length === 0) {
    return null;
  }

  let startHour = times[0].hour;
  let startMinute = times[0].minute;
  let timeStart = times[0].start;
  let timeEnd = times[0].end;
  for (let i = 0; i + 1 < times.length; i++) {
    const from = times[i];
    const to = times[i + 1];
    const between = rest.substring(from.end, to.start).trim();
    if (!RANGE_SEPARATOR.test(between)) {
      continue;
    }
    const samePeriod = to.hour < 12 && from.hour >= 12 &&
      (to.hour + 12) * 60 + to.minute > from.hour * 60 + from.minute;
    const endHour = to.prefix.length === 0 && samePeriod ? to.hour + 12 : to.hour;
    if (endHour < 0 || endHour > 23) {
      continue;
    }
    let span = (endHour * 60 + to.minute) - (from.hour * 60 + from.minute);
    if (span <= 0) {
      span += 24 * 60;
    }
    duration = Math.max(5, Math.min(24 * 60, span));
    startHour = from.hour;
    startMinute = from.minute;
    timeStart = from.start;
    timeEnd = to.end;
    break;
  }
  if (startHour < 0 || startHour > 23 || startMinute < 0 || startMinute > 59) {
    return null;
  }

  // 把时间点连同前后紧贴的期限词一起剪掉
  let fromIdx = timeStart;
  let toIdx = timeEnd;
  const before = DEADLINE_BEFORE.exec(rest.substring(0, fromIdx));
  if (before !== null) {
    fromIdx = before.index;
  }
  const after = DEADLINE_AFTER.exec(rest.substring(toIdx));
  if (after !== null) {
    toIdx = toIdx + after[0].length;
  }
  rest = rest.substring(0, fromIdx) + rest.substring(toIdx);

  const baseDate = date !== null ? date : new Date(nowDate.getFullYear(), nowDate.getMonth(), nowDate.getDate());
  const start = new Date(baseDate.getFullYear(), baseDate.getMonth(), baseDate.getDate(), startHour, startMinute, 0, 0);
  if (isNaN(start.getTime())) {
    return null;
  }
  let finalStart = start;
  if (finalStart.getTime() < now) {
    if (todayExplicit) {
      // 原文写「今天/今晚」就留在今天，不悄悄挪到明天
    } else if (!dateExplicit) {
      finalStart = new Date(start.getFullYear(), start.getMonth(), start.getDate() + 1, startHour, startMinute, 0, 0);
    } else if (baseDate.getFullYear() === nowDate.getFullYear() && baseDate.getMonth() === nowDate.getMonth() &&
      baseDate.getDate() === nowDate.getDate()) {
      finalStart = new Date(start.getFullYear(), start.getMonth(), start.getDate() + 1, startHour, startMinute, 0, 0);
    } else {
      finalStart = new Date(start.getFullYear() + 1, start.getMonth(), start.getDate(), startHour, startMinute, 0, 0);
    }
  }
  const title = cleanTitle(rest, raw);
  if (title === null) {
    return null;
  }
  return new QuickResult(title, finalStart.getTime(), duration);
}
