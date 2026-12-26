/**
 * 跨设备同步 · 快照二进制格式 + 配对码（ArkTS 移植自 Android 3.22.0 SyncSnapshot.kt / PairCode.kt）。
 * 与 Android 逐字节兼容：BNSNAP01 快照 v1/v2、BNSYNC1. 配对码（CRC32 大端）。
 */
import {
  MAX_SNAPSHOT_BYTES, MAX_STRING_BYTES, MAX_VERSIONS, MAX_VECTOR_CLOCKS, SyncFormatException, SyncVersion,
  TodoContent, base64UrlDecode, base64UrlNoPad, bytesToHex, checkEndpoint, decodeUtf8Strict, newRandomBytes,
  newSyncId, utf8Bytes, validateVersion, validateVersions
} from './SyncModels';
import { compareVersion, registerSnapshotEncoder } from './SyncMath';
import { SyncSpaceName, SpaceDoc, SpaceDocCodec, SyncDeviceName } from './SpaceDoc';
import { hilog } from '@kit.PerformanceAnalysisKit';

export const SNAP_MAGIC = 'BNSNAP01';
export const SNAP_V1 = 1;
export const SNAP_V2 = 2;
export const SNAP_V3 = 3;
/** v4：v2 的版本记录 + 空间文档 i32 长度 + 原始 UTF-8 字节（不再受 16KB 字符串上限）；小文档仍编 v3。 */
export const SNAP_V4 = 4;

class Sink {
  private buf: number[] = [];

  raw(bytes: Uint8Array): void {
    for (let i = 0; i < bytes.length; i++) {
      this.buf.push(bytes[i] & 0xff);
    }
  }

  u8(v: number): void {
    this.buf.push(v & 0xff);
  }

  u16(v: number): void {
    this.buf.push((v >>> 8) & 0xff);
    this.buf.push(v & 0xff);
  }

  i32(v: number): void {
    this.buf.push((v >>> 24) & 0xff);
    this.buf.push((v >>> 16) & 0xff);
    this.buf.push((v >>> 8) & 0xff);
    this.buf.push(v & 0xff);
  }

  i64(v: number): void {
    // JS number 安全整数最大 2^53；高位补 0（版本序号/时间不会超过 2^53）
    const hi = Math.floor(v / 4294967296);
    const lo = v - hi * 4294967296;
    this.buf.push((hi >>> 24) & 0xff);
    this.buf.push((hi >>> 16) & 0xff);
    this.buf.push((hi >>> 8) & 0xff);
    this.buf.push(hi & 0xff);
    this.buf.push((lo >>> 24) & 0xff);
    this.buf.push((lo >>> 16) & 0xff);
    this.buf.push((lo >>> 8) & 0xff);
    this.buf.push(lo & 0xff);
  }

  bool(v: boolean): void {
    this.buf.push(v ? 1 : 0);
  }

  str(v: string): void {
    const b = utf8Bytes(v);
    if (b.length > MAX_STRING_BYTES) {
      throw new SyncFormatException('bad-string');
    }
    this.u16(b.length);
    this.raw(b);
  }

  toBytes(): Uint8Array {
    return new Uint8Array(this.buf);
  }
}

class Source {
  private bytes: Uint8Array;
  private pos: number = 0;

  constructor(bytes: Uint8Array) {
    this.bytes = bytes;
  }

  remaining(): number {
    return this.bytes.length - this.pos;
  }

  private need(n: number): void {
    if (n < 0 || this.remaining() < n) {
      throw new SyncFormatException('truncated');
    }
  }

  u8(): number {
    this.need(1);
    const v = this.bytes[this.pos] & 0xff;
    this.pos++;
    return v;
  }

  u16(): number {
    return (this.u8() << 8) | this.u8();
  }

  i32(): number {
    return this.u8() * 16777216 + (this.u8() << 16) + (this.u8() << 8) + this.u8();
  }

  i64(): number {
    let v = 0;
    for (let i = 0; i < 8; i++) {
      v = v * 256 + this.u8();
    }
    return v;
  }

  bool(): boolean {
    const b = this.u8();
    if (b === 0) {
      return false;
    }
    if (b === 1) {
      return true;
    }
    throw new SyncFormatException('bad-boolean');
  }

  raw(n: number): Uint8Array {
    this.need(n);
    const out = this.bytes.slice(this.pos, this.pos + n);
    this.pos += n;
    return out;
  }

  str(): string {
    const n = this.u16();
    if (n > MAX_STRING_BYTES) {
      throw new SyncFormatException('bad-string');
    }
    return decodeUtf8Strict(this.raw(n));
  }
}

function isV1Content(c: TodoContent): boolean {
  return c.kind === 'bellnote' && !c.allDay && c.location === null && c.rrule === null &&
    c.durationRaw === null && !c.readOnly && c.ownerDevice.length === 0;
}

function writeVersion(sink: Sink, v: SyncVersion, format: number): void {
  sink.str(v.todoId);
  sink.str(v.deviceId);
  sink.i64(v.seq);
  const devices: string[] = [];
  v.vector.forEach((x: number, d: string) => {
    devices.push(d);
  });
  devices.sort();
  sink.u16(devices.length);
  for (let i = 0; i < devices.length; i++) {
    sink.str(devices[i]);
    sink.i64(v.vector.get(devices[i]) as number);
  }
  const c = v.content;
  sink.bool(c.present);
  sink.str(c.title);
  sink.i64(c.startMillis);
  sink.i32(c.durationMinutes);
  sink.bool(c.note !== null);
  if (c.note !== null) {
    sink.str(c.note);
  }
  sink.str(c.repeat);
  if (format !== SNAP_V1) {
    sink.str(c.kind);
    sink.bool(c.allDay);
    sink.bool(c.location !== null);
    if (c.location !== null) {
      sink.str(c.location);
    }
    sink.bool(c.rrule !== null);
    if (c.rrule !== null) {
      sink.str(c.rrule);
    }
    sink.bool(c.durationRaw !== null);
    if (c.durationRaw !== null) {
      sink.str(c.durationRaw);
    }
    sink.bool(c.readOnly);
    sink.str(c.ownerDevice);
  }
}

function readVersion(src: Source, format: number): SyncVersion {
  const v = new SyncVersion();
  v.todoId = src.str();
  v.deviceId = src.str();
  v.seq = src.i64();
  const size = src.u16();
  if (size <= 0 || size > MAX_VECTOR_CLOCKS) {
    throw new SyncFormatException('bad-vector');
  }
  for (let i = 0; i < size; i++) {
    const d = src.str();
    const val = src.i64();
    if (v.vector.has(d)) {
      throw new SyncFormatException('bad-vector');
    }
    v.vector.set(d, val);
  }
  const c = new TodoContent();
  c.present = src.bool();
  c.title = src.str();
  c.startMillis = src.i64();
  c.durationMinutes = src.i32();
  const hasNote = src.bool();
  c.note = hasNote ? src.str() : null;
  c.repeat = src.str();
  if (format !== SNAP_V1) {
    c.kind = src.str();
    c.allDay = src.bool();
    c.location = src.bool() ? src.str() : null;
    c.rrule = src.bool() ? src.str() : null;
    c.durationRaw = src.bool() ? src.str() : null;
    c.readOnly = src.bool();
    c.ownerDevice = src.str();
  }
  v.content = c;
  return v;
}

/**
 * 编码快照。doc=null 时保持旧行为（v1/v2）；doc 非空时编 v3（v2 的版本记录 + 末尾空间文档字符串）。
 * 旧调用方 encodeSnapshot(versions) 不受影响。
 */
export function encodeSnapshot(versions: SyncVersion[], doc: SpaceDoc | null = null): Uint8Array {
  const sorted = versions.slice();
  sorted.sort((a: SyncVersion, b: SyncVersion) => compareVersion(a, b));
  const err = validateVersions(sorted);
  if (err.length > 0) {
    throw new SyncFormatException(err);
  }
  let allV1 = true;
  for (let i = 0; i < sorted.length; i++) {
    if (!isV1Content(sorted[i].content)) {
      allV1 = false;
      break;
    }
  }
  const docText = doc !== null ? SpaceDocCodec.encode(doc) : '';
  const docBytes = doc !== null ? utf8Bytes(docText) : new Uint8Array(0);
  const format = doc !== null ? (docBytes.length > MAX_STRING_BYTES ? SNAP_V4 : SNAP_V3) :
    (allV1 ? SNAP_V1 : SNAP_V2);
  const sink = new Sink();
  sink.raw(utf8Bytes(SNAP_MAGIC));
  sink.u8(format);
  sink.i32(sorted.length);
  for (let i = 0; i < sorted.length; i++) {
    if (i > 0 && compareVersion(sorted[i - 1], sorted[i]) >= 0) {
      throw new SyncFormatException('bad-order');
    }
    writeVersion(sink, sorted[i], format === SNAP_V3 || format === SNAP_V4 ? SNAP_V2 : format);
  }
  if (format === SNAP_V3) {
    sink.str(docText);
  } else if (format === SNAP_V4) {
    if (docBytes.length > MAX_SNAPSHOT_BYTES) {
      throw new SyncFormatException('too-large');
    }
    sink.i32(docBytes.length);
    sink.raw(docBytes);
  }
  const out = sink.toBytes();
  if (out.length > MAX_SNAPSHOT_BYTES) {
    throw new SyncFormatException('too-large');
  }
  return out;
}

export class DecodedSnapshot {
  versions: SyncVersion[] = [];
  doc: SpaceDoc | null = null;
}

/** 解出「版本 + 随包空间文档」；v1/v2 的 doc 为 null。校验与 Android decodeWithDoc 一致。 */
export function decodeSnapshotWithDoc(bytes: Uint8Array): DecodedSnapshot {
  if (bytes.length > MAX_SNAPSHOT_BYTES) {
    throw new SyncFormatException('too-large');
  }
  const src = new Source(bytes);
  const magic = src.raw(8);
  if (decodeUtf8Strict(magic) !== SNAP_MAGIC) {
    throw new SyncFormatException('bad-magic');
  }
  const format = src.u8();
  if (format !== SNAP_V1 && format !== SNAP_V2 && format !== SNAP_V3 && format !== SNAP_V4) {
    throw new SyncFormatException('bad-version');
  }
  const count = src.i32();
  if (count < 0 || count > MAX_VERSIONS) {
    throw new SyncFormatException('bad-count');
  }
  const out: SyncVersion[] = [];
  const keys = new Set<string>();
  let prev: SyncVersion | null = null;
  const versionFormat = format === SNAP_V3 || format === SNAP_V4 ? SNAP_V2 : format;
  for (let i = 0; i < count; i++) {
    const v = readVersion(src, versionFormat);
    const err = validateVersion(v);
    if (err.length > 0) {
      throw new SyncFormatException(err);
    }
    if (prev !== null && compareVersion(prev, v) >= 0) {
      throw new SyncFormatException('bad-order');
    }
    if (keys.has(v.key())) {
      throw new SyncFormatException('duplicate-version');
    }
    keys.add(v.key());
    out.push(v);
    prev = v;
  }
  const res = new DecodedSnapshot();
  res.versions = out;
  if (format === SNAP_V3 || format === SNAP_V4) {
    let raw = '';
    if (format === SNAP_V3) {
      raw = src.str();
    } else {
      const n = src.i32();
      if (n < 0 || n > MAX_SNAPSHOT_BYTES) {
        throw new SyncFormatException('bad-space-doc');
      }
      raw = decodeUtf8Strict(src.raw(n));
    }
    const doc = SpaceDocCodec.decode(raw);
    if (doc === null) {
      throw new SyncFormatException('bad-space-doc');
    }
    if (doc.ownerDevice.length > 0 && !/^[0-9a-f]{32}$/.test(doc.ownerDevice)) {
      throw new SyncFormatException('bad-space-doc');
    }
    for (let i = 0; i < doc.devices.length; i++) {
      if (!/^[0-9a-f]{32}$/.test(doc.devices[i].deviceId)) {
        throw new SyncFormatException('bad-space-doc');
      }
    }
    doc.events.forEach((m, id) => {
      if (!/^[0-9a-f]{32}$/.test(id)) {
        throw new SyncFormatException('bad-space-doc');
      }
    });
    res.doc = doc;
  }
  if (src.remaining() !== 0) {
    throw new SyncFormatException('trailing-bytes');
  }
  return res;
}

export function decodeSnapshot(bytes: Uint8Array): SyncVersion[] {
  return decodeSnapshotWithDoc(bytes).versions;
}

registerSnapshotEncoder((vers: SyncVersion[]) => encodeSnapshot(vers));

// ---------------- 配对码 / 同步空间 ----------------

export const PAIR_PREFIX = 'BNSYNC1.';
export const SCOPE_BELLNOTE = 'bellnote';
export const SCOPE_ALL_CALENDAR = 'all_calendar';
const KEY_BYTES = 32;
const MAX_SERVER_BYTES = 512;
const MAX_TOPIC_CHARS = 64;
const PAIR_MAGIC = 'BNPK';

export class SyncSpace {
  server: string = '';
  spaceId: string = '';
  topic: string = '';
  keyBase64: string = '';
  scope: string = SCOPE_BELLNOTE;
  /** 空间名（v3 配对码携带）；null = 旧码/未命名。 */
  spaceName: string | null = null;
  /** 域主设备号（v3 携带）；空 = 旧码。 */
  ownerDevice: string = '';
  /** 换锁代数；每换一次钥匙 +1。 */
  epoch: number = 0;
  /** 空间文档受保护字段的 revision（v3 配对码末尾 8 字节；旧码没有=0）。 */
  revision: number = 0;

  keyBytes(): Uint8Array {
    return base64UrlDecode(this.keyBase64);
  }

  hasV3Meta(): boolean {
    return this.spaceName !== null || this.ownerDevice.length > 0 || this.epoch > 0;
  }
}

const CRC_TABLE: number[] = (() => {
  const t: number[] = [];
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) {
      c = ((c & 1) !== 0) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
    }
    t.push(c >>> 0);
  }
  return t;
})();

export function crc32(bytes: Uint8Array): number {
  let c = 0xffffffff;
  for (let i = 0; i < bytes.length; i++) {
    c = CRC_TABLE[(c ^ (bytes[i] & 0xff)) & 0xff] ^ (c >>> 8);
  }
  return (c ^ 0xffffffff) >>> 0;
}

function isSyncTopic(t: string): boolean {
  return /^bellnote-sync-[0-9a-f]{32}$/.test(t);
}

function writePairStr(out: number[], s: string): void {
  const b = utf8Bytes(s);
  if (b.length > 0xffff) {
    throw new SyncFormatException('bad-string');
  }
  out.push((b.length >>> 8) & 0xff);
  out.push(b.length & 0xff);
  for (let i = 0; i < b.length; i++) {
    out.push(b[i] & 0xff);
  }
}

export function newSpace(server: string, scope: string, spaceName: string | null = null,
  ownerDevice: string = '', epoch: number = 0): SyncSpace {
  const check = checkEndpoint(server);
  if (!check.ok) {
    throw new SyncFormatException('bad-server');
  }
  if (spaceName !== null && SyncSpaceName.valid(spaceName) === null) {
    throw new SyncFormatException('bad-space-name');
  }
  if (ownerDevice.length > 0 && !/^[0-9a-f]{32}$/.test(ownerDevice)) {
    throw new SyncFormatException('bad-owner');
  }
  if (epoch < 0) {
    throw new SyncFormatException('bad-version');
  }
  const space = new SyncSpace();
  space.server = check.normalized;
  space.topic = 'bellnote-sync-' + bytesToHex(newRandomBytes(16));
  space.spaceId = newSyncId();
  space.keyBase64 = base64UrlNoPad(newRandomBytes(KEY_BYTES));
  space.scope = scope;
  space.spaceName = spaceName;
  space.ownerDevice = ownerDevice;
  space.epoch = epoch;
  return space;
}

/** 换锁：同一个空间（空间号不变）、全新随机主题 + 新 256 位钥匙、epoch+1；空间名/域主保留。 */
export function rotateSpace(space: SyncSpace): SyncSpace {
  const fresh = newSpace(space.server, space.scope, space.spaceName, space.ownerDevice, space.epoch + 1);
  fresh.spaceId = space.spaceId;
  fresh.revision = space.revision;
  return fresh;
}

export function encodePairCode(space: SyncSpace): string {
  const check = checkEndpoint(space.server);
  if (!check.ok || check.normalized !== space.server) {
    throw new SyncFormatException('bad-server');
  }
  if (!/^[0-9a-f]{32}$/.test(space.spaceId)) {
    throw new SyncFormatException('bad-space');
  }
  if (!isSyncTopic(space.topic)) {
    throw new SyncFormatException('bad-topic');
  }
  const key = space.keyBytes();
  if (key.length !== KEY_BYTES) {
    throw new SyncFormatException('bad-key');
  }
  const v3 = space.hasV3Meta();
  if (v3) {
    if (space.spaceName !== null && SyncSpaceName.valid(space.spaceName) === null) {
      throw new SyncFormatException('bad-space-name');
    }
    if (space.ownerDevice.length > 0 && !/^[0-9a-f]{32}$/.test(space.ownerDevice)) {
      throw new SyncFormatException('bad-owner');
    }
    if (space.epoch < 0) {
      throw new SyncFormatException('bad-version');
    }
  } else if (space.scope !== SCOPE_BELLNOTE) {
    // 无 v3 元数据时仍只出「仅 Bellnote」v1 码（与旧版逐字节一致）；系统日历范围未实现，不出 v2 码。
    throw new SyncFormatException('bad-scope');
  }
  const body: number[] = [];
  const magic = utf8Bytes(PAIR_MAGIC);
  for (let i = 0; i < magic.length; i++) {
    body.push(magic[i]);
  }
  const version = v3 ? 3 : 1;
  body.push(version);
  writePairStr(body, space.server);
  writePairStr(body, space.spaceId);
  writePairStr(body, space.topic);
  for (let i = 0; i < key.length; i++) {
    body.push(key[i] & 0xff);
  }
  if (version === 3) {
    body.push(space.scope === SCOPE_ALL_CALENDAR ? 1 : 0);
    writePairStr(body, space.spaceName === null ? '' : space.spaceName);
    writePairStr(body, space.ownerDevice);
    const e = space.epoch;
    body.push((e >>> 24) & 0xff);
    body.push((e >>> 16) & 0xff);
    body.push((e >>> 8) & 0xff);
    body.push(e & 0xff);
    // 新版 v3 码末尾带 8 字节 revision（对齐 Android PairCode；旧 v3 码没有这 8 字节）。
    let r = Math.max(0, Math.floor(space.revision));
    for (let i = 7; i >= 0; i--) {
      const part = r % 256;
      body.push(part);
      r = Math.floor(r / 256);
    }
  }
  const payload = new Uint8Array(body);
  const crc = crc32(payload);
  const withCrc = new Uint8Array(payload.length + 4);
  withCrc.set(payload, 0);
  withCrc[payload.length] = (crc >>> 24) & 0xff;
  withCrc[payload.length + 1] = (crc >>> 16) & 0xff;
  withCrc[payload.length + 2] = (crc >>> 8) & 0xff;
  withCrc[payload.length + 3] = crc & 0xff;
  return PAIR_PREFIX + base64UrlNoPad(withCrc);
}

class PairReader {
  private bytes: Uint8Array;
  private pos: number = 0;

  constructor(bytes: Uint8Array) {
    this.bytes = bytes;
  }

  remaining(): number {
    return this.bytes.length - this.pos;
  }

  raw(n: number): Uint8Array {
    if (n < 0 || this.remaining() < n) {
      throw new SyncFormatException('bad-pair-code');
    }
    const out = this.bytes.slice(this.pos, this.pos + n);
    this.pos += n;
    return out;
  }

  u8(): number {
    return this.raw(1)[0] & 0xff;
  }

  str(maxBytes: number): string {
    const n = (this.u8() << 8) | this.u8();
    if (n > maxBytes) {
      throw new SyncFormatException('bad-pair-code');
    }
    return decodeUtf8Strict(this.raw(n));
  }
}

export function decodePairCode(raw: string): SyncSpace {
  let text = raw.trim().split(/\s+/).join('');
  if (!text.startsWith(PAIR_PREFIX)) {
    throw new SyncFormatException('bad-pair-code');
  }
  const encoded = text.substring(PAIR_PREFIX.length);
  if (encoded.length === 0 || encoded.length > 4096) {
    throw new SyncFormatException('bad-pair-code');
  }
  let bytes: Uint8Array;
  try {
    bytes = base64UrlDecode(encoded);
  } catch (e) {
    hilog.warn(0x0001, 'BellnoteSync', 'pair decode b64 failed, encLen=%{public}d', encoded.length);
    throw new SyncFormatException('bad-pair-code');
  }
  if (bytes.length < 4 + 1 + 4) {
    throw new SyncFormatException('bad-pair-code');
  }
  const payload = bytes.slice(0, bytes.length - 4);
  const expected = ((bytes[bytes.length - 4] & 0xff) * 16777216) + ((bytes[bytes.length - 3] & 0xff) << 16) +
    ((bytes[bytes.length - 2] & 0xff) << 8) + (bytes[bytes.length - 1] & 0xff);
  const actual = crc32(payload);
  if (expected !== actual) {
    hilog.warn(0x0001, 'BellnoteSync', 'pair decode crc mismatch, bytes=%{public}d', bytes.length);
    throw new SyncFormatException('bad-pair-code');
  }
  const src = new PairReader(payload);
  if (decodeUtf8Strict(src.raw(4)) !== PAIR_MAGIC) {
    hilog.warn(0x0001, 'BellnoteSync', 'pair decode bad magic');
    throw new SyncFormatException('bad-pair-code');
  }
  const version = src.u8();
  if (version !== 1 && version !== 2 && version !== 3) {
    hilog.warn(0x0001, 'BellnoteSync', 'pair decode bad version=%{public}d', version);
    throw new SyncFormatException('bad-version');
  }
  const space = new SyncSpace();
  space.server = src.str(MAX_SERVER_BYTES);
  space.spaceId = src.str(64);
  space.topic = src.str(MAX_TOPIC_CHARS);
  const key = src.raw(KEY_BYTES);
  if (version === 1) {
    space.scope = SCOPE_BELLNOTE;
  } else {
    const s = src.u8();
    if (s === 0) {
      space.scope = SCOPE_BELLNOTE;
    } else if (s === 1) {
      space.scope = SCOPE_ALL_CALENDAR;
    } else {
      throw new SyncFormatException('bad-scope');
    }
  }
  if (version === 3) {
    const rawName = src.str(MAX_SERVER_BYTES);
    if (rawName.length > 0) {
      const validName = SyncSpaceName.valid(rawName);
      if (validName === null) {
        throw new SyncFormatException('bad-space-name');
      }
      space.spaceName = validName;
    } else {
      space.spaceName = null;
    }
    space.ownerDevice = src.str(64);
    if (space.ownerDevice.length > 0 && !/^[0-9a-f]{32}$/.test(space.ownerDevice)) {
      throw new SyncFormatException('bad-pair-code');
    }
    const a = src.u8();
    const b = src.u8();
    const c = src.u8();
    const d = src.u8();
    const epoch = a * 16777216 + (b << 16) + (c << 8) + d;
    if (epoch < 0) {
      throw new SyncFormatException('bad-version');
    }
    space.epoch = epoch;
    // 早期 v3 码没有 revision；为兼容，剩余正好 8 字节时才读（新码总是带）。
    if (src.remaining() === 8) {
      const rb = src.raw(8);
      let rev = 0;
      for (let i = 0; i < 8; i++) {
        rev = rev * 256 + (rb[i] & 0xff);
      }
      space.revision = rev;
    }
  }
  if (src.remaining() !== 0) {
    hilog.warn(0x0001, 'BellnoteSync', 'pair decode trailing remaining=%{public}d', src.remaining());
    throw new SyncFormatException('bad-pair-code');
  }
  const check = checkEndpoint(space.server);
  if (!check.ok || check.normalized !== space.server) {
    hilog.warn(0x0001, 'BellnoteSync', 'pair decode bad server');
    throw new SyncFormatException('bad-server');
  }
  if (!/^[0-9a-f]{32}$/.test(space.spaceId)) {
    hilog.warn(0x0001, 'BellnoteSync', 'pair decode bad spaceid len=%{public}d', space.spaceId.length);
    throw new SyncFormatException('bad-pair-code');
  }
  if (!isSyncTopic(space.topic)) {
    throw new SyncFormatException('bad-topic');
  }
  space.keyBase64 = base64UrlNoPad(key);
  hilog.info(0x0001, 'BellnoteSync', 'pair decode ok textLen=%{public}d', text.length);
  return space;
}
