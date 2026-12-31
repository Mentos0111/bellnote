/**
 * 跨设备同步 · 纯数据模型与校验（ArkTS 移植自 Android 3.22.0 app/src/main/java/com/bellnote/sync/SyncModels.kt）。
 * 规则/字段/限制值与 Android 一致；本轮只支持「仅 Bellnote 账本」范围，
 * 但编解码仍能读 v2 快照里的日历字段（读到 calendar 记录时由引擎按 scope-mismatch 拒绝）。
 */
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';

export const KIND_BELLNOTE = 'bellnote';
export const KIND_CALENDAR = 'calendar';
export const REPEATS: string[] = ['NONE', 'DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY'];

export const MAX_TITLE_CHARS = 200;
export const MAX_NOTE_CHARS = 4096;
export const MAX_STRING_BYTES = 16384;
export const MAX_LOCATION_CHARS = 512;
export const MAX_RRULE_CHARS = 4096;
export const MAX_DURATION_RAW_CHARS = 64;
export const MIN_START_MILLIS = 946684800000;
export const MAX_START_MILLIS = 4102444800000;
export const MAX_DURATION_MINUTES = 366 * 24 * 60;
export const MAX_VECTOR_CLOCKS = 256;
export const MAX_VERSIONS = 50000;
export const MAX_SNAPSHOT_BYTES = 4 * 1024 * 1024;
export const MAX_COMPRESSED_BYTES = 2 * 1024 * 1024;
export const HEADER_BYTES = 26;
export const MAX_PACKAGE_BYTES = MAX_COMPRESSED_BYTES + HEADER_BYTES;

export class SyncFormatException extends Error {
  code: string;

  constructor(code: string, message?: string) {
    super(message === undefined ? code : message);
    this.code = code;
    this.name = 'SyncFormatException';
  }
}

/**
 * 本机侧错误（读账本/版本/链接/基线失败、有 pending 没收尾、本机数据状态读不出…）。
 * 与「同步包坏/校验不过」的 SyncFormatException 区分：联网同步时这类错误绝不能把快照 markSeen/ignored 当成功，
 * 必须 error=code、游标不前进、ok=false，下一轮重试。
 */
export class SyncLocalException extends SyncFormatException {
  constructor(code: string, message?: string) {
    super(code, message);
    this.name = 'SyncLocalException';
  }
}

export class TodoContent {
  title: string = '';
  startMillis: number = 0;
  durationMinutes: number = 0;
  note: string | null = null;
  repeat: string = 'NONE';
  present: boolean = true;
  kind: string = KIND_BELLNOTE;
  allDay: boolean = false;
  location: string | null = null;
  rrule: string | null = null;
  durationRaw: string | null = null;
  readOnly: boolean = false;
  ownerDevice: string = '';

  isCalendar(): boolean {
    return this.kind === KIND_CALENDAR;
  }

  normalized(): TodoContent {
    const c = new TodoContent();
    c.title = this.title.trim();
    c.startMillis = this.startMillis;
    c.durationMinutes = this.durationMinutes;
    c.note = this.note === null ? null : (this.note.length === 0 ? null : this.note);
    c.repeat = this.repeat;
    c.present = this.present;
    c.kind = this.kind;
    c.allDay = this.allDay;
    c.location = this.location === null ? null : (this.location.trim().length === 0 ? null : this.location.trim());
    c.rrule = this.rrule === null ? null : (this.rrule.trim().length === 0 ? null : this.rrule.trim());
    c.durationRaw = this.durationRaw === null ? null :
      (this.durationRaw.trim().length === 0 ? null : this.durationRaw.trim());
    c.readOnly = this.readOnly;
    c.ownerDevice = this.ownerDevice;
    return c;
  }

  static tombstoneOf(old: TodoContent): TodoContent {
    const t = old.normalized();
    const c = new TodoContent();
    c.title = t.title.split('\u0000').join('').substring(0, MAX_TITLE_CHARS).trim();
    c.startMillis = (t.startMillis >= MIN_START_MILLIS && t.startMillis <= MAX_START_MILLIS) ? t.startMillis : 0;
    c.durationMinutes = (t.durationMinutes >= 1 && t.durationMinutes <= MAX_DURATION_MINUTES) ? t.durationMinutes : 0;
    c.repeat = REPEATS.indexOf(t.repeat) >= 0 ? t.repeat : 'NONE';
    c.present = false;
    c.kind = KIND_BELLNOTE;
    // 3.22.4：全天是两种 kind 都有的内容属性，bellnote 墓碑也要保留。
    c.allDay = t.allDay;
    return c;
  }

  sameAs(o: TodoContent): boolean {
    const a = this.normalized();
    const b = o.normalized();
    return a.title === b.title && a.startMillis === b.startMillis && a.durationMinutes === b.durationMinutes &&
      a.note === b.note && a.repeat === b.repeat && a.present === b.present &&
      a.kind === b.kind && a.allDay === b.allDay && a.location === b.location && a.rrule === b.rrule &&
      a.durationRaw === b.durationRaw && a.readOnly === b.readOnly && a.ownerDevice === b.ownerDevice;
  }

  sameSyncedFields(o: TodoContent): boolean {
    const a = this.normalized();
    const b = o.normalized();
    a.ownerDevice = '';
    b.ownerDevice = '';
    return a.sameAs(b);
  }

  static forLedger(title: string, startMillis: number, durationMinutes: number, note: string | null,
    repeat: string, present: boolean, allDay: boolean = false): TodoContent {
    const c = new TodoContent();
    c.title = title;
    c.startMillis = startMillis;
    c.durationMinutes = durationMinutes;
    c.note = (note === null || note.length === 0) ? null : note;
    c.repeat = repeat;
    c.present = present;
    c.allDay = allDay;
    return c.normalized();
  }
}

export class SyncVersion {
  todoId: string = '';
  deviceId: string = '';
  seq: number = 0;
  vector: Map<string, number> = new Map<string, number>();
  content: TodoContent = new TodoContent();

  key(): string {
    return this.deviceId + ':' + this.seq;
  }

  withTodoId(id: string): SyncVersion {
    const v = new SyncVersion();
    v.todoId = id;
    v.deviceId = this.deviceId;
    v.seq = this.seq;
    v.vector = new Map<string, number>(this.vector);
    v.content = this.content;
    return v;
  }
}

export function isNum(v: number): boolean {
  return typeof v === 'number' && Number.isFinite(v);
}

/** 校验内容；合法返回空串，非法返回机器码（不含正文）。 */
export function validateContent(c: TodoContent): string {
  const title = c.title;
  if (title.length > MAX_TITLE_CHARS) {
    return 'bad-title';
  }
  if (title !== title.trim()) {
    return 'bad-title';
  }
  if (title.indexOf('\u0000') >= 0) {
    return 'bad-title';
  }
  if (c.note !== null) {
    if (c.note.length > MAX_NOTE_CHARS) {
      return 'bad-note';
    }
    if (c.note.indexOf('\u0000') >= 0) {
      return 'bad-note';
    }
  }
  if (REPEATS.indexOf(c.repeat) < 0) {
    return 'bad-repeat';
  }
  if (c.kind !== KIND_BELLNOTE && c.kind !== KIND_CALENDAR) {
    return 'bad-kind';
  }
  if (c.kind !== KIND_CALENDAR) {
    // Bellnote 待办允许 allDay（跨设备同步全天属性）；其余日历专属字段仍禁止。
    if (c.location !== null || c.rrule !== null || c.durationRaw !== null || c.readOnly ||
      c.ownerDevice.length > 0) {
      return 'bad-kind';
    }
  }
  if (c.ownerDevice.length > 0 && !isHexId(c.ownerDevice)) {
    return 'bad-owner';
  }
  if (c.location !== null) {
    if (c.location.length > MAX_LOCATION_CHARS || c.location.indexOf('\u0000') >= 0) {
      return 'bad-location';
    }
  }
  if (c.rrule !== null) {
    if (c.rrule.length > MAX_RRULE_CHARS || c.rrule.indexOf('\u0000') >= 0) {
      return 'bad-rrule';
    }
  }
  if (c.durationRaw !== null) {
    if (c.durationRaw.length > MAX_DURATION_RAW_CHARS || c.durationRaw.indexOf('\u0000') >= 0) {
      return 'bad-duration-raw';
    }
  }
  if (c.present) {
    if (title.trim().length === 0) {
      return 'bad-title';
    }
    if (c.startMillis < MIN_START_MILLIS || c.startMillis > MAX_START_MILLIS) {
      return 'bad-start';
    }
    if (!isNum(c.durationMinutes) || c.durationMinutes < 1 || c.durationMinutes > MAX_DURATION_MINUTES) {
      return 'bad-duration';
    }
    return '';
  }
  if (c.startMillis !== 0 && (c.startMillis < MIN_START_MILLIS || c.startMillis > MAX_START_MILLIS)) {
    return 'bad-start';
  }
  if (!isNum(c.durationMinutes) || c.durationMinutes < 0 || c.durationMinutes > MAX_DURATION_MINUTES) {
    return 'bad-duration';
  }
  return '';
}

export function validateVersion(v: SyncVersion): string {
  if (!isHexId(v.todoId)) {
    return 'bad-todo-id';
  }
  if (!isHexId(v.deviceId)) {
    return 'bad-device-id';
  }
  if (!isNum(v.seq) || v.seq <= 0 || Math.floor(v.seq) !== v.seq) {
    return 'bad-seq';
  }
  const vec = v.vector;
  if (vec.size === 0 || vec.size > MAX_VECTOR_CLOCKS) {
    return 'bad-vector';
  }
  let own = -1;
  let bad = false;
  vec.forEach((seq: number, device: string) => {
    if (!isHexId(device) || !isNum(seq) || seq <= 0 || Math.floor(seq) !== seq) {
      bad = true;
    }
    if (device === v.deviceId) {
      own = seq;
    }
  });
  if (bad) {
    return 'bad-vector';
  }
  if (own < 0 || own < v.seq) {
    return 'bad-vector';
  }
  return validateContent(v.content);
}

export function validateVersions(list: SyncVersion[]): string {
  if (list.length > MAX_VERSIONS) {
    return 'too-many-versions';
  }
  const keys = new Set<string>();
  for (let i = 0; i < list.length; i++) {
    const v = list[i];
    const err = validateVersion(v);
    if (err.length > 0) {
      return err;
    }
    if (keys.has(v.key())) {
      return 'duplicate-version';
    }
    keys.add(v.key());
    if (v.content.present && utf8Length(v.content.title) > MAX_STRING_BYTES) {
      return 'bad-title';
    }
    if (v.content.note !== null && utf8Length(v.content.note) > MAX_STRING_BYTES) {
      return 'bad-note';
    }
  }
  return '';
}

// ---------------- 字节 / UTF-8 / 十六进制 / Base64 小工具 ----------------

const HEX_CHARS = '0123456789abcdef';

export function bytesToHex(bytes: Uint8Array): string {
  let out = '';
  for (let i = 0; i < bytes.length; i++) {
    const v = bytes[i] & 0xff;
    out += HEX_CHARS.charAt(v >> 4) + HEX_CHARS.charAt(v & 0x0f);
  }
  return out;
}

export function hexToBytes(text: string): Uint8Array | null {
  if (text.length % 2 !== 0) {
    return null;
  }
  const out = new Uint8Array(text.length / 2);
  for (let i = 0; i < out.length; i++) {
    const hi = parseInt(text.charAt(i * 2), 16);
    const lo = parseInt(text.charAt(i * 2 + 1), 16);
    if (isNaN(hi) || isNaN(lo)) {
      return null;
    }
    out[i] = ((hi << 4) | lo) & 0xff;
  }
  return out;
}

export function isHexId(raw: string): boolean {
  if (raw.length !== 32) {
    return false;
  }
  for (let i = 0; i < raw.length; i++) {
    const ch = raw.charAt(i);
    const ok = (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f');
    if (!ok) {
      return false;
    }
  }
  return true;
}

export function newRandomBytes(count: number): Uint8Array {
  const rand = cryptoFramework.createRandom();
  const blob = rand.generateRandomSync(count);
  const data = blob.data;
  const out = new Uint8Array(count);
  for (let i = 0; i < count && i < data.length; i++) {
    out[i] = data[i];
  }
  return out;
}

export function newSyncId(): string {
  return bytesToHex(newRandomBytes(16));
}

export function utf8Bytes(s: string): Uint8Array {
  if (s.length === 0) {
    return new Uint8Array(0);
  }
  const enc = new util.TextEncoder();
  const out = enc.encodeInto(s);
  if (out === undefined || out === null) {
    return new Uint8Array(0);
  }
  return out;
}

export function utf8Length(s: string): number {
  return utf8Bytes(s).length;
}

export function decodeUtf8Strict(raw: Uint8Array): string {
  const dec = util.TextDecoder.create('utf-8', { fatal: true, ignoreBOM: true });
  try {
    return dec.decodeToString(raw);
  } catch (e) {
    throw new SyncFormatException('bad-string');
  }
}

export function concatBytes(parts: Uint8Array[]): Uint8Array {
  let total = 0;
  for (let i = 0; i < parts.length; i++) {
    total += parts[i].length;
  }
  const out = new Uint8Array(total);
  let pos = 0;
  for (let i = 0; i < parts.length; i++) {
    out.set(parts[i], pos);
    pos += parts[i].length;
  }
  return out;
}

export function bytesEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) {
    return false;
  }
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) {
      return false;
    }
  }
  return true;
}

export function base64UrlNoPad(bytes: Uint8Array): string {
  const helper = new util.Base64Helper();
  let s = helper.encodeToStringSync(bytes, util.Type.BASIC_URL_SAFE);
  while (s.endsWith('=')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

export function base64UrlDecode(text: string): Uint8Array {
  const helper = new util.Base64Helper();
  let s = text;
  const mod = s.length % 4;
  if (mod !== 0) {
    s = s + '='.repeat(4 - mod);
  }
  return helper.decodeSync(s, util.Type.BASIC_URL_SAFE);
}

export function bytesToNumberBE(bytes: Uint8Array, off: number, len: number): number {
  let v = 0;
  for (let i = 0; i < len; i++) {
    v = v * 256 + (bytes[off + i] & 0xff);
  }
  return v;
}

export function numberToBytesBE(v: number, len: number): Uint8Array {
  const out = new Uint8Array(len);
  let n = v;
  for (let i = len - 1; i >= 0; i--) {
    out[i] = n % 256;
    n = Math.floor(n / 256);
  }
  return out;
}

/** 大端 64 位；用 JS number（安全整数范围足够表达版本序号/时间）。 */
export function numberToBytesBE64(v: number): Uint8Array {
  const out = new Uint8Array(8);
  let n = v;
  for (let i = 7; i >= 0; i--) {
    out[i] = n % 256;
    n = Math.floor(n / 256);
  }
  return out;
}

// ---------------- ntfy 服务器地址规则（对齐 util/NtfyEndpoint.kt） ----------------

export const NTFY_DEFAULT = 'https://ntfy.sh';

export class EndpointCheck {
  ok: boolean = false;
  normalized: string = '';
  reason: string = '';

  constructor(ok: boolean, normalized: string, reason: string) {
    this.ok = ok;
    this.normalized = normalized;
    this.reason = reason;
  }
}

export function isPrivateHost(host: string): boolean {
  let h = host.trim().toLowerCase();
  if (h.startsWith('[')) {
    h = h.substring(1);
  }
  if (h.endsWith(']')) {
    h = h.substring(0, h.length - 1);
  }
  if (h.length === 0) {
    return false;
  }
  if (h === 'localhost' || h.endsWith('.local')) {
    return true;
  }
  const parts = h.split('.');
  if (parts.length === 4) {
    const nums: number[] = [];
    for (let i = 0; i < 4; i++) {
      if (!/^[0-9]+$/.test(parts[i])) {
        return false;
      }
      const n = parseInt(parts[i], 10);
      if (n < 0 || n > 255) {
        return false;
      }
      nums.push(n);
    }
    const a = nums[0];
    const b = nums[1];
    return a === 10 || a === 127 || (a === 172 && b >= 16 && b <= 31) ||
      (a === 192 && b === 168) || (a === 169 && b === 254);
  }
  if (h === '::1') {
    return true;
  }
  return h.startsWith('fe80:') || h.startsWith('fc') || h.startsWith('fd');
}

function hostOf(url: string): string {
  let withoutScheme = url;
  const idx = url.indexOf('://');
  if (idx >= 0) {
    withoutScheme = url.substring(idx + 3);
  }
  let authority = withoutScheme;
  const slash = withoutScheme.indexOf('/');
  if (slash >= 0) {
    authority = withoutScheme.substring(0, slash);
  }
  if (authority.startsWith('[')) {
    let h = authority.substring(1);
    const close = h.indexOf(']');
    if (close >= 0) {
      h = h.substring(0, close);
    }
    return h;
  }
  const colon = authority.indexOf(':');
  return colon >= 0 ? authority.substring(0, colon) : authority;
}

export function normalizeEndpoint(raw: string): string {
  let text = raw.trim();
  while (text.endsWith('/')) {
    text = text.substring(0, text.length - 1);
  }
  if (text.length === 0) {
    return NTFY_DEFAULT;
  }
  if (text === 'http:' || text === 'https:') {
    return raw.trim();
  }
  const lower = text.toLowerCase();
  if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
    const host = hostOf(text);
    text = (isPrivateHost(host) ? 'http://' : 'https://') + text;
  }
  return text;
}

export function checkEndpoint(raw: string): EndpointCheck {
  const normalized = normalizeEndpoint(raw);
  const lower = normalized.toLowerCase();
  let scheme = '';
  if (lower.startsWith('https://')) {
    scheme = 'https';
  } else if (lower.startsWith('http://')) {
    scheme = 'http';
  } else {
    return new EndpointCheck(false, normalized, '只支持 http:// 或 https://');
  }
  const rest = normalized.substring(scheme.length + 3);
  const authority = rest.split('/')[0].split('?')[0].split('#')[0];
  const host = hostOf(scheme + '://' + authority);
  if (host.length === 0 || host.indexOf(' ') >= 0) {
    return new EndpointCheck(false, normalized, '没认出服务器地址');
  }
  if (scheme === 'http' && !isPrivateHost(host)) {
    return new EndpointCheck(false, normalized,
      'http:// 只用于家里的局域网地址（192.168 / 10 / 172.16 开头）；公网服务器请用 https://');
  }
  return new EndpointCheck(true, normalized, '');
}
