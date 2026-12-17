/**
 * 跨设备同步 · 联网中转（ArkTS 移植自 Android 3.22.0 SyncRemote.kt）。
 * 只搬密文：把 BNSYNC01 整包切成 <4KB 的 BNSYNC-N1|<snapshotId>|<index>|<total>|<totalB64Len>|<payload>
 * 文本分片发到专用随机主题，/json?poll=1 拉回后按 snapshotId 组齐。不落日志、不带正文/主题。
 */
import { http } from '@kit.NetworkKit';
import {
  SyncFormatException, base64UrlDecode, base64UrlNoPad, bytesToHex, isHexId, newSyncId, utf8Length
} from './SyncModels';

export const ENV_MAGIC = 'BNSYNC-N1';
export const MAX_HTTP_BODY_BYTES = 3800;
export const MAX_CHUNK_CHARS = 3600;
export const MAX_NET_PACKAGE_BYTES = 64 * 1024;
export const MAX_NET_CHUNKS = 256;
export const MAX_NET_B64_CHARS = Math.floor((MAX_NET_PACKAGE_BYTES + 2) / 3) * 4;
export const MAX_FETCH_MESSAGES = 2000;
export const PENDING_CHUNK_GRACE_SECONDS = 600;
export const FETCH_OVERLAP_SECONDS = 120;

export class SyncChunk {
  snapshotId: string = '';
  index: number = 0;
  total: number = 0;
  totalLength: number = 0;
  payload: string = '';
}

export function packEnvelope(packageBytes: Uint8Array, snapshotId: string): string[] {
  if (!isHexId(snapshotId)) {
    throw new SyncFormatException('bad-snapshot-id');
  }
  if (packageBytes.length === 0) {
    throw new SyncFormatException('empty-snapshot');
  }
  if (packageBytes.length > MAX_NET_PACKAGE_BYTES) {
    throw new SyncFormatException('too-large-network');
  }
  const b64 = base64UrlNoPad(packageBytes);
  const total = Math.ceil(b64.length / MAX_CHUNK_CHARS);
  if (total < 1 || total > MAX_NET_CHUNKS) {
    throw new SyncFormatException('too-large-network');
  }
  const out: string[] = [];
  for (let i = 0; i < total; i++) {
    const start = i * MAX_CHUNK_CHARS;
    const end = Math.min(b64.length, start + MAX_CHUNK_CHARS);
    const part = b64.substring(start, end);
    const line = ENV_MAGIC + '|' + snapshotId + '|' + i + '|' + total + '|' + b64.length + '|' + part;
    if (utf8Length(line) >= MAX_HTTP_BODY_BYTES) {
      throw new SyncFormatException('chunk-too-large');
    }
    out.push(line);
  }
  return out;
}

function parseStrictInt(s: string): number {
  if (!/^[0-9]+$/.test(s)) {
    return -1;
  }
  const n = parseInt(s, 10);
  return Number.isFinite(n) ? n : -1;
}

export function parseEnvelope(body: string): SyncChunk | null {
  const s = body.trim();
  if (!s.startsWith(ENV_MAGIC + '|')) {
    return null;
  }
  const p = s.split('|');
  if (p.length !== 6 || p[0] !== ENV_MAGIC) {
    return null;
  }
  if (!isHexId(p[1])) {
    return null;
  }
  const index = parseStrictInt(p[2]);
  const total = parseStrictInt(p[3]);
  const totalLength = parseStrictInt(p[4]);
  const payload = p[5];
  if (total < 1 || total > MAX_NET_CHUNKS) {
    return null;
  }
  if (index < 0 || index >= total) {
    return null;
  }
  if (totalLength < 1 || totalLength > MAX_NET_B64_CHARS) {
    return null;
  }
  if (payload.length === 0 || payload.length > MAX_CHUNK_CHARS) {
    return null;
  }
  if (!/^[A-Za-z0-9_-]+$/.test(payload)) {
    return null;
  }
  const c = new SyncChunk();
  c.snapshotId = p[1];
  c.index = index;
  c.total = total;
  c.totalLength = totalLength;
  c.payload = payload;
  return c;
}

class EnvelopeGroup {
  total: number = 0;
  totalLength: number = 0;
  parts: (string | null)[] = [];
  count: number = 0;
  poisoned: boolean = false;
  earliestTimeSeconds: number = Number.MAX_SAFE_INTEGER;

  constructor(total: number, totalLength: number) {
    this.total = total;
    this.totalLength = totalLength;
    this.parts = new Array<string | null>(total).fill(null);
  }
}

export class SyncEnvelopeGrouper {
  private groups: Map<string, EnvelopeGroup> = new Map<string, EnvelopeGroup>();
  private completed: Map<string, Uint8Array> = new Map<string, Uint8Array>();
  private maxGroups: number = 64;

  offer(body: string, timeSeconds: number): string | null {
    const c = parseEnvelope(body);
    if (c === null) {
      return null;
    }
    if (this.completed.has(c.snapshotId)) {
      return null;
    }
    let g = this.groups.get(c.snapshotId);
    if (g === undefined) {
      if (this.groups.size >= this.maxGroups) {
        let oldest: string | null = null;
        this.groups.forEach((v: EnvelopeGroup, k: string) => {
          if (oldest === null) {
            oldest = k;
          }
        });
        if (oldest === null) {
          return null;
        }
        this.groups.delete(oldest);
      }
      g = new EnvelopeGroup(c.total, c.totalLength);
      this.groups.set(c.snapshotId, g);
    }
    if (timeSeconds > 0 && timeSeconds < g.earliestTimeSeconds) {
      g.earliestTimeSeconds = timeSeconds;
    }
    if (g.total !== c.total || g.totalLength !== c.totalLength) {
      g.poisoned = true;
      this.groups.delete(c.snapshotId);
      return null;
    }
    const prev = g.parts[c.index];
    if (prev !== null) {
      if (prev !== c.payload) {
        g.poisoned = true;
        this.groups.delete(c.snapshotId);
      }
      return null;
    }
    g.parts[c.index] = c.payload;
    g.count++;
    if (g.poisoned || g.count !== g.total) {
      return null;
    }
    let joined = '';
    for (let i = 0; i < g.parts.length; i++) {
      const part = g.parts[i];
      if (part === null) {
        return null;
      }
      joined += part;
    }
    if (joined.length !== g.totalLength) {
      this.groups.delete(c.snapshotId);
      return null;
    }
    let bytes: Uint8Array;
    try {
      bytes = base64UrlDecode(joined);
    } catch (e) {
      this.groups.delete(c.snapshotId);
      return null;
    }
    if (bytes.length === 0 || bytes.length > MAX_NET_PACKAGE_BYTES) {
      this.groups.delete(c.snapshotId);
      return null;
    }
    this.completed.set(c.snapshotId, bytes);
    this.groups.delete(c.snapshotId);
    return c.snapshotId;
  }

  completedSnapshots(): string[] {
    const out: string[] = [];
    this.completed.forEach((v: Uint8Array, k: string) => {
      out.push(k);
    });
    return out;
  }

  completedBytes(snapshotId: string): Uint8Array | null {
    const v = this.completed.get(snapshotId);
    return v === undefined ? null : v;
  }

  dropPendingOlderThan(cutoffSeconds: number): number {
    const before = this.groups.size;
    const drop: string[] = [];
    this.groups.forEach((g: EnvelopeGroup, k: string) => {
      if (g.earliestTimeSeconds !== Number.MAX_SAFE_INTEGER && g.earliestTimeSeconds < cutoffSeconds) {
        drop.push(k);
      }
    });
    for (let i = 0; i < drop.length; i++) {
      this.groups.delete(drop[i]);
    }
    return before - this.groups.size;
  }

  pendingMinTimeSeconds(): number {
    let min = 0;
    this.groups.forEach((g: EnvelopeGroup) => {
      if (!g.poisoned && g.earliestTimeSeconds !== Number.MAX_SAFE_INTEGER) {
        if (min === 0 || g.earliestTimeSeconds < min) {
          min = g.earliestTimeSeconds;
        }
      }
    });
    return min;
  }
}

export class RemoteMessage {
  id: string = '';
  timeSeconds: number = 0;
  body: string = '';
}

interface NdjsonLine {
  event?: string;
  id?: string;
  time?: number;
  message?: string;
}

/** 只取 event=message 且正文以 BNSYNC-N1 开头的行（ntfy 的 json?poll=1 响应是 NDJSON）。 */
export function parseNdjson(raw: string): RemoteMessage[] {
  const out: RemoteMessage[] = [];
  const lines = raw.split('\n');
  for (let i = 0; i < lines.length && out.length < MAX_FETCH_MESSAGES; i++) {
    const t = lines[i].trim();
    if (t.length === 0 || t.charAt(0) !== '{') {
      continue;
    }
    let v: NdjsonLine;
    try {
      v = JSON.parse(t) as NdjsonLine;
    } catch (e) {
      continue;
    }
    if (v.event !== 'message' || typeof v.message !== 'string') {
      continue;
    }
    if (!v.message.startsWith(ENV_MAGIC)) {
      continue;
    }
    const m = new RemoteMessage();
    m.id = typeof v.id === 'string' ? v.id : '';
    m.timeSeconds = typeof v.time === 'number' ? v.time : 0;
    m.body = v.message;
    out.push(m);
  }
  return out;
}

export function sinceParam(lastFetchSeconds: number): string {
  if (lastFetchSeconds <= 0) {
    return 'all';
  }
  return String(Math.max(1, lastFetchSeconds - FETCH_OVERLAP_SECONDS));
}

export function advanceCursor(previous: number, messages: RemoteMessage[]): number {
  let newest = 0;
  for (let i = 0; i < messages.length; i++) {
    if (messages[i].timeSeconds > newest) {
      newest = messages[i].timeSeconds;
    }
  }
  return newest > previous ? newest : previous;
}

export class TrackerState {
  publishedDigest: string = '';
  seenIds: string[] = [];
  backfillPending: boolean = false;
  lastPublishedAt: number = 0;
}

export class RemoteSyncTracker {
  private published: string = '';
  private seenIds: string[] = [];
  private needBackfill: boolean = false;
  private lastPublishedAt: number = 0;

  constructor(state: TrackerState) {
    this.published = state.publishedDigest;
    this.needBackfill = state.backfillPending;
    this.lastPublishedAt = state.lastPublishedAt;
    for (let i = 0; i < state.seenIds.length; i++) {
      if (isHexId(state.seenIds[i])) {
        this.seenIds.push(state.seenIds[i]);
      }
    }
  }

  isNew(snapshotId: string): boolean {
    return this.seenIds.indexOf(snapshotId) < 0;
  }

  markSeen(snapshotId: string): void {
    if (!isHexId(snapshotId)) {
      return;
    }
    const idx = this.seenIds.indexOf(snapshotId);
    if (idx >= 0) {
      this.seenIds.splice(idx, 1);
    }
    this.seenIds.push(snapshotId);
    while (this.seenIds.length > 96) {
      this.seenIds.shift();
    }
  }

  onIncomingApplied(snapshotDigest: string, localDigestAfter: string): void {
    if (snapshotDigest === localDigestAfter) {
      this.needBackfill = false;
      this.published = localDigestAfter;
    } else {
      this.needBackfill = true;
    }
  }

  shouldPublish(localDigest: string, nowMillis: number): boolean {
    return localDigest !== this.published || this.needBackfill || this.lastPublishedAt <= 0 ||
      nowMillis - this.lastPublishedAt >= 60 * 60 * 1000;
  }

  onPublished(localDigest: string, snapshotId: string, nowMillis: number): void {
    this.published = localDigest;
    this.lastPublishedAt = nowMillis;
    this.markSeen(snapshotId);
    this.needBackfill = false;
  }

  toState(): TrackerState {
    const s = new TrackerState();
    s.publishedDigest = this.published;
    s.seenIds = this.seenIds.slice();
    s.backfillPending = this.needBackfill;
    s.lastPublishedAt = this.lastPublishedAt;
    return s;
  }
}

export class WireException extends Error {
  reason: string = '';

  constructor(reason: string) {
    super(reason);
    this.reason = reason;
    this.name = 'WireException';
  }
}

/** 真正打 ntfy（@kit.NetworkKit http）。失败只抛机器码，不带 URL/主题/正文。 */
export class NtfySyncWire {
  private server: string;
  private topic: string;

  constructor(server: string, topic: string) {
    this.server = server;
    this.topic = topic;
  }

  private base(): string {
    if (!/^bellnote-sync-[0-9a-f]{32}$/.test(this.topic)) {
      throw new WireException('bad-topic');
    }
    let b = this.server;
    while (b.endsWith('/')) {
      b = b.substring(0, b.length - 1);
    }
    if (!b.startsWith('https://') && !b.startsWith('http://')) {
      throw new WireException('bad-server');
    }
    return b;
  }

  async fetchMessages(sinceSeconds: number): Promise<RemoteMessage[]> {
    const b = this.base();
    const url = b + '/' + this.topic + '/json?poll=1&since=' + sinceParam(sinceSeconds);
    let req: http.HttpRequest | null = null;
    let resp: http.HttpResponse;
    try {
      req = http.createHttp();
      resp = await req.request(url, {
        method: http.RequestMethod.GET,
        connectTimeout: 8000,
        readTimeout: 15000,
        header: { 'Accept': 'application/x-ndjson' }
      });
    } catch (e) {
      if (req !== null) {
        try {
          await req.destroy();
        } catch (e2) {
        }
      }
      throw new WireException('net-error');
    }
    try {
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        throw new WireException('http-' + resp.responseCode);
      }
      if (typeof resp.result !== 'string') {
        throw new WireException('response-too-large');
      }
      return parseNdjson(resp.result as string);
    } finally {
      try {
        await req.destroy();
      } catch (e3) {
      }
    }
  }

  async publish(body: string): Promise<boolean> {
    const b = this.base();
    if (utf8Length(body) >= 4096) {
      return false;
    }
    let req: http.HttpRequest | null = null;
    try {
      req = http.createHttp();
      const resp = await req.request(b + '/' + this.topic, {
        method: http.RequestMethod.POST,
        connectTimeout: 8000,
        readTimeout: 12000,
        header: { 'Content-Type': 'text/plain; charset=utf-8' },
        extraData: body
      });
      return resp.responseCode >= 200 && resp.responseCode < 300;
    } catch (e) {
      return false;
    } finally {
      if (req !== null) {
        try {
          await req.destroy();
        } catch (e2) {
        }
      }
    }
  }
}

export function describeNetError(code: string): string {
  if (code.length === 0) {
    return '';
  }
  if (code === 'not-enabled') {
    return '同步还没开启';
  }
  if (code === 'too-large-network') {
    return '同步包太大（联网上限 64KB），请用离线同步包';
  }
  if (code === 'publish-failed') {
    return '发布到 ntfy 失败：网络不通或被服务器拒绝';
  }
  if (code.startsWith('http-')) {
    return 'ntfy 返回 HTTP ' + code.substring(5);
  }
  if (code.startsWith('net-')) {
    return '网络不通（' + code.substring(4) + '）';
  }
  if (code === 'bad-server') {
    return '服务器地址不对（公网必须 https）';
  }
  if (code === 'bad-topic') {
    return '同步专用主题不可用';
  }
  if (code === 'response-too-large') {
    return 'ntfy 缓存响应太大，已放弃这次拉取';
  }
  if (code === 'chunk-too-large') {
    return '分片过大（内部错误）';
  }
  if (code === 'sync-stale') {
    return '同步时本机状态又变了，下一轮会重试';
  }
  if (code === 'apply-partial') {
    return '有内容没写进日历/账本，会重试';
  }
  if (code === 'pending-unsynced') {
    return '上次有修改还没收尾，先回首页/对账完成后再同步';
  }
  if (code === 'links-read-failed' || code === 'baseline-read-failed') {
    return '本机同步映射/基线数据坏了，本轮没有改任何数据';
  }
  if (code === 'ledger-read-failed') {
    return '读本机账本失败，本轮没有改任何数据，请稍后重试';
  }
  if (code === 'version-read-failed') {
    return '本机同步版本数据坏了，本轮没有改任何数据；可到同步页停用后重新新建/加入同步空间';
  }
  if (code === 'sync-not-ready') {
    return '同步还没准备好（缺设备号），请停用后重新新建 / 加入同步空间';
  }
  if (code === 'internal-error') {
    return '同步时本机出了内部错误（本机数据没动），请稍后重试';
  }
  if (code === 'sync-state-unreadable') {
    return '同步状态读不出来，已拒绝这次操作；请到「跨设备同步」检查一下';
  }
  return '联网同步失败（' + code + '）';
}
