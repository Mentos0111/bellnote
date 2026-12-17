import { quickParse } from './QuickParse';

/** Android 3.22.0 parser/ScreenTextParser.kt 的移植：整段屏幕文字 → 若干条待办（纯规则、不联网）。 */

export class ScreenSpec {
  title: string = '';
  startMillis: number = 0;
  durationMinutes: number = 15;
  note: string = '';

  constructor(title: string, startMillis: number, durationMinutes: number, note: string) {
    this.title = title;
    this.startMillis = startMillis;
    this.durationMinutes = durationMinutes;
    this.note = note;
  }
}

export class ScreenLine {
  raw: string = '';
  spec: ScreenSpec = new ScreenSpec('', 0, 15, '');

  constructor(raw: string, spec: ScreenSpec) {
    this.raw = raw;
    this.spec = spec;
  }
}

const NOISE: string[] = [
  '微信', '通讯录', '发现', '我', '返回', '取消', '确定', '发送', '搜索',
  '更多', '设置', '关闭', '全部', '加载中', '正在输入', '按住 说话'
];

const PURE_TIME = /^\d{1,2}[:：]\d{2}$/;
const PURE_DATE = /^\d{1,2}[-/月]\d{1,2}日?$/;
const BADGE = /^\[\d+条\]|^\d+条$/;

const TIME_TOKENS: RegExp[] = [
  /\d{4}\s*[-/年]\s*\d{1,2}\s*[-/月]\s*\d{1,2}\s*[日号]?/g,
  /\d{1,2}\s*月\s*\d{1,2}\s*[日号]/g,
  /\d{1,2}[-/]\d{1,2}/g,
  /\d{1,2}[:：]\d{2}/g,
  /(这|本|下)?(周|星期|礼拜)[一二三四五六日天]/g,
  /(今|明|后|大后)(天|日|晚|早)/g
];
const LEFT_OVER = /[\s,，.。:：/\-—~、|·()（）\[\]【】]+/g;

function clean(raw: string): string {
  let t = raw.trim().replace(/^[\[|【（(]/, '');
  t = t.replace(/\s{2,}/g, ' ');
  return t.trim();
}

function isTimeOnly(line: string): boolean {
  let rest = line;
  for (let i = 0; i < TIME_TOKENS.length; i++) {
    rest = rest.replace(TIME_TOKENS[i], ' ');
  }
  rest = rest.replace(LEFT_OVER, '');
  return rest.length === 0;
}

function isNoise(line: string): boolean {
  let found = false;
  for (let i = 0; i < NOISE.length; i++) {
    if (NOISE[i] === line) {
      found = true;
      break;
    }
  }
  if (found) {
    return true;
  }
  if (PURE_TIME.test(line) || PURE_DATE.test(line)) {
    return true;
  }
  if (BADGE.test(line)) {
    return true;
  }
  if (!/[A-Za-z\u4e00-\u9fff]/.test(line)) {
    return true;
  }
  return false;
}

function joinNearbyTimes(lines: string[], index: number): string {
  const before: string[] = [];
  let i = index - 1;
  while (i >= 0 && before.length < 2 && isTimeOnly(lines[i])) {
    before.unshift(lines[i]);
    i--;
  }
  const after: string[] = [];
  let j = index + 1;
  while (j < lines.length && after.length < 2 && isTimeOnly(lines[j])) {
    after.push(lines[j]);
    j++;
  }
  if (before.length === 0 && after.length === 0) {
    return lines[index];
  }
  const all = before.concat([lines[index]]).concat(after);
  return all.join(' ');
}

export function scanScreenText(text: string, now: number, maxItems: number): ScreenLine[] {
  if (text.trim().length === 0) {
    return [];
  }
  const rawLines = text.split('\n');
  const lines: string[] = [];
  for (let i = 0; i < rawLines.length; i++) {
    const c = clean(rawLines[i]);
    if (c.length > 0) {
      lines.push(c);
    }
  }
  if (lines.length === 0) {
    return [];
  }
  const result: ScreenLine[] = [];
  const seen = new Set<string>();
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (line.length < 2) {
      continue;
    }
    if (isNoise(line)) {
      continue;
    }
    if (isTimeOnly(line)) {
      continue;
    }
    const parsed = quickParse(joinNearbyTimes(lines, i), now) ?? quickParse(line, now);
    if (parsed === null) {
      continue;
    }
    const title = parsed.title.trim();
    if (title.length < 2) {
      continue;
    }
    if (/^[0-9:：\-/. ]+$/.test(title)) {
      continue;
    }
    if (isTimeOnly(title)) {
      continue;
    }
    const key = title.toLowerCase();
    if (seen.has(key)) {
      continue;
    }
    seen.add(key);
    result.push(new ScreenLine(line, new ScreenSpec(
      title.substring(0, 20), parsed.startMillis, parsed.durationMinutes,
      line.length > title.length ? line : ''
    )));
    if (result.length >= maxItems) {
      break;
    }
  }
  return result;
}

export function parseScreenText(text: string, now: number, maxItems: number): ScreenSpec[] {
  const lines = scanScreenText(text, now, maxItems);
  const out: ScreenSpec[] = [];
  for (let i = 0; i < lines.length; i++) {
    out.push(lines[i].spec);
  }
  return out;
}

function tomorrow9(now: number): number {
  const d = new Date(now);
  d.setDate(d.getDate() + 1);
  d.setHours(9, 0, 0, 0);
  return d.getTime();
}

export function fallbackScreenSpec(text: string, now: number): ScreenSpec | null {
  const rawLines = text.split('\n');
  let candidate = '';
  for (let i = 0; i < rawLines.length; i++) {
    const c = clean(rawLines[i]);
    if (c.length >= 4 && c.length <= 40 && !isNoise(c) && !isTimeOnly(c) && c.length > candidate.length) {
      candidate = c;
    }
  }
  if (candidate.length === 0) {
    return null;
  }
  return new ScreenSpec(candidate.substring(0, 20), tomorrow9(now), 15,
    candidate.length > 20 ? candidate : '');
}
