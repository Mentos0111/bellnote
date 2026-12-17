/**
 * 设置 → 备份 的纯逻辑（逐字对齐 Android 3.22.0）：
 *  - util/ConfigCode.kt     配置码 BN1.<4位CRC32十六进制>.<base64url 内容>
 *  - util/IcsExport.kt      导出 .ics（UTC 时间、VCALENDAR/VEVENT、转义）
 *  - util/LedgerBackup.kt   备份账本 JSON（只导出，不导入）
 *
 * 这里只做字符串/字节变换，不碰文件、偏好或界面，方便单独核对。
 * 输入是鸿蒙本地账本的条目（LedgerEntry：repeat 存中文标签、eventId 存字符串、note 存空串当没有）。
 */
import { util } from '@kit.ArkTS';
import { crc32 } from '../sync/SyncCodec';
import { base64UrlDecode, base64UrlNoPad, utf8Bytes } from '../sync/SyncModels';
import { LedgerEntry } from '../model/ReconcileModel';

// ---------------- 配置码 ----------------

const CONFIG_PREFIX = 'BN1';
const CONFIG_VERSION = '1';
const CONFIG_SEP = '\u0001';

/** 解码结果：ok=true 时 payload 有效；失败时 reason 是原版给用户的那句话。 */
export class ConfigDecoded {
  ok: boolean = false;
  reason: string = '';
  theme: string = '';
  topic: string = '';
}

function crcShort(bytes: Uint8Array): string {
  let s = crc32(bytes).toString(16);
  while (s.length < 8) {
    s = '0' + s;
  }
  return s.substring(s.length - 4);
}

function utf8DecodeLoose(bytes: Uint8Array): string {
  // Android bytes.toString(Charsets.UTF_8) 遇到坏字节是替换，不抛错；这里保持一致。
  const dec = util.TextDecoder.create('utf-8', { ignoreBOM: true });
  return dec.decodeToString(bytes);
}

/** ConfigCode.encode(theme, topic)：v=1\x01t=<theme>\x01n=<topic> → BN1.<crc>.<base64url 无填充>。 */
export function configEncode(theme: string, topic: string): string {
  const body = 'v=' + CONFIG_VERSION + CONFIG_SEP +
    't=' + theme.split(CONFIG_SEP).join(' ').trim() + CONFIG_SEP +
    'n=' + topic.split(CONFIG_SEP).join(' ').trim();
  const bytes = utf8Bytes(body);
  return CONFIG_PREFIX + '.' + crcShort(bytes) + '.' + base64UrlNoPad(bytes);
}

function configFail(reason: string): ConfigDecoded {
  const d = new ConfigDecoded();
  d.ok = false;
  d.reason = reason;
  return d;
}

/** ConfigCode.decode(raw)：去空白、BN1. 前缀（不分大小写）、三段、CRC 校验、v=1、配色必填。 */
export function configDecode(raw: string): ConfigDecoded {
  const text = raw.replace(/[ \t\n\r\f\v]+/g, '');
  if (text.length === 0) {
    return configFail('先把配置码粘贴进来');
  }
  if (!text.toLowerCase().startsWith(CONFIG_PREFIX.toLowerCase() + '.')) {
    return configFail('这不像 Bellnote 配置码：应该以 ' + CONFIG_PREFIX + ' 开头');
  }
  const parts: string[] = text.split('.');
  if (parts.length !== 3) {
    return configFail('配置码格式不对：中间少了分隔符或复制不全');
  }
  const checksum = parts[1].toLowerCase();
  let bytes: Uint8Array;
  try {
    bytes = base64UrlDecode(parts[2]);
  } catch (e) {
    return configFail('配置码里的内容读不出来，可能复制时少了一段');
  }
  if (crcShort(bytes) !== checksum) {
    return configFail('配置码校验没过：转发时可能少了字符，让对方重新复制一遍');
  }
  let decodedText = '';
  try {
    decodedText = utf8DecodeLoose(bytes);
  } catch (e) {
    return configFail('配置码里的内容读不出来，可能复制时少了一段');
  }
  const fields = decodedText.split(CONFIG_SEP);
  const map = new Map<string, string>();
  for (let i = 0; i < fields.length; i++) {
    const at = fields[i].indexOf('=');
    if (at > 0) {
      map.set(fields[i].substring(0, at), fields[i].substring(at + 1));
    }
  }
  const version = map.get('v');
  if (version === undefined || version !== CONFIG_VERSION) {
    return configFail('这串配置码是更新版本 App 生成的，先升级 Bellnote');
  }
  let theme = map.get('t');
  if (theme === undefined) {
    theme = '';
  }
  let topic = map.get('n');
  if (topic === undefined) {
    topic = '';
  }
  theme = theme.trim();
  topic = topic.trim();
  if (theme.length === 0 && topic.length === 0) {
    return configFail('配置码里没有可导入的设置');
  }
  if (theme.length === 0) {
    return configFail('配置码里没有配色，请对方重新生成');
  }
  const d = new ConfigDecoded();
  d.ok = true;
  d.theme = theme;
  d.topic = topic;
  return d;
}

// ---------------- 导出文件的时间戳 ----------------

function pad2(n: number): string {
  return n < 10 ? '0' + n : '' + n;
}

/** 文件名用的本地时间 yyyyMMdd-HHmm（Android SimpleDateFormat("yyyyMMdd-HHmm", CHINA)）。 */
export function stampForFile(now: number): string {
  const d = new Date(now);
  return '' + d.getFullYear() + pad2(d.getMonth() + 1) + pad2(d.getDate()) + '-' +
    pad2(d.getHours()) + pad2(d.getMinutes());
}

/** ICS 的 UTC 时间 yyyyMMdd'T'HHmmss'Z'。 */
function icsStamp(millis: number): string {
  const d = new Date(millis);
  return '' + d.getUTCFullYear() + pad2(d.getUTCMonth() + 1) + pad2(d.getUTCDate()) + 'T' +
    pad2(d.getUTCHours()) + pad2(d.getUTCMinutes()) + pad2(d.getUTCSeconds()) + 'Z';
}

// ---------------- .ics ----------------

/** Android RepeatRule.name（枚举名）；鸿蒙账本里存的是中文标签。 */
function repeatName(raw: string): string {
  if (raw === '每天' || raw === 'DAILY') {
    return 'DAILY';
  }
  if (raw === '每周' || raw === 'WEEKLY') {
    return 'WEEKLY';
  }
  if (raw === '每月' || raw === 'MONTHLY') {
    return 'MONTHLY';
  }
  if (raw === '每年' || raw === 'YEARLY') {
    return 'YEARLY';
  }
  return 'NONE';
}

/** Android RepeatRule.rrule。 */
function repeatRrule(raw: string): string {
  if (raw === '每天' || raw === 'DAILY') {
    return 'FREQ=DAILY';
  }
  if (raw === '每周' || raw === 'WEEKLY') {
    return 'FREQ=WEEKLY';
  }
  if (raw === '每月' || raw === 'MONTHLY') {
    return 'FREQ=MONTHLY';
  }
  if (raw === '每年' || raw === 'YEARLY') {
    return 'FREQ=YEARLY';
  }
  return '';
}

/** IcsExport.escape：反斜杠 → 分号 → 逗号 → CRLF/LF（顺序不能反）。 */
export function icsEscape(raw: string): string {
  return raw.split('\\').join('\\\\')
    .split(';').join('\\;')
    .split(',').join('\\,')
    .split('\r\n').join('\\n')
    .split('\n').join('\\n');
}

/** IcsExport.build(items, now)：与 Android 逐行同格式（CRLF 换行、UTC 时间、UID 规则）。 */
export function buildIcs(items: LedgerEntry[], now: number): string {
  let out = '';
  out += 'BEGIN:VCALENDAR\r\n';
  out += 'VERSION:2.0\r\n';
  out += 'PRODID:-//Bellnote//Todo export//CN\r\n';
  out += 'CALSCALE:GREGORIAN\r\n';
  out += 'X-WR-CALNAME:Bellnote 待办\r\n';
  for (let i = 0; i < items.length; i++) {
    const item = items[i];
    const end = item.startMillis + item.durationMinutes * 60000;
    out += 'BEGIN:VEVENT\r\n';
    out += 'UID:bellnote-' + item.id + '-' + item.startMillis + '@local\r\n';
    out += 'DTSTAMP:' + icsStamp(now) + '\r\n';
    out += 'DTSTART:' + icsStamp(item.startMillis) + '\r\n';
    out += 'DTEND:' + icsStamp(end) + '\r\n';
    out += 'SUMMARY:' + icsEscape(item.title) + '\r\n';
    if (item.note.trim().length > 0) {
      out += 'DESCRIPTION:' + icsEscape(item.note) + '\r\n';
    }
    const rrule = repeatRrule(item.repeat);
    if (rrule.length > 0) {
      out += 'RRULE:' + rrule + '\r\n';
    }
    out += 'END:VEVENT\r\n';
  }
  out += 'END:VCALENDAR\r\n';
  return out;
}

// ---------------- 账本 JSON ----------------

/** LedgerBackup.quote：只转 JSON 必须的字符，控制字符写成 \\uXXXX。 */
export function ledgerQuote(raw: string): string {
  let out = '"';
  for (let i = 0; i < raw.length; i++) {
    const c = raw.charAt(i);
    const code = raw.charCodeAt(i);
    if (c === '"') {
      out += '\\"';
    } else if (c === '\\') {
      out += '\\\\';
    } else if (c === '\n') {
      out += '\\n';
    } else if (c === '\r') {
      out += '\\r';
    } else if (c === '\t') {
      out += '\\t';
    } else if (code < 32) {
      let hex = code.toString(16);
      while (hex.length < 4) {
        hex = '0' + hex;
      }
      out += '\\u' + hex;
    } else {
      out += c;
    }
  }
  return out + '"';
}

/** Android LocalTodo.eventId 是 Long；鸿蒙账本存字符串（'' / '0' = 还没写进日历）→ 按数字输出。 */
function eventIdNumber(raw: string): string {
  const t = raw.trim();
  if (t.length === 0) {
    return '0';
  }
  if (/^-?[0-9]+$/.test(t)) {
    const n = Number(t);
    if (Number.isFinite(n)) {
      return '' + n;
    }
  }
  return '0';
}

/** LedgerBackup.toJson(items, now)：字段顺序、缩进、换行与 Android 逐字一致。 */
export function buildLedgerJson(items: LedgerEntry[], now: number): string {
  let out = '';
  out += '{\n';
  out += '  "app": "bellnote",\n';
  out += '  "exported_at": ' + now + ',\n';
  out += '  "count": ' + items.length + ',\n';
  out += '  "items": [\n';
  for (let i = 0; i < items.length; i++) {
    const item = items[i];
    out += '    {';
    out += '"title": ' + ledgerQuote(item.title) + ', ';
    out += '"start_millis": ' + item.startMillis + ', ';
    out += '"duration_minutes": ' + item.durationMinutes + ', ';
    out += '"repeat": ' + ledgerQuote(repeatName(item.repeat)) + ', ';
    out += '"source": ' + ledgerQuote(item.source) + ', ';
    out += '"event_id": ' + eventIdNumber(item.eventId) + ', ';
    out += '"note": ' + (item.note.length > 0 ? ledgerQuote(item.note) : 'null');
    out += '}';
    if (i !== items.length - 1) {
      out += ',';
    }
    out += '\n';
  }
  out += '  ]\n';
  out += '}\n';
  return out;
}
