/**
 * 跨设备同步 · 引擎（ArkTS 移植自 Android 3.22.0 SyncEngine.kt 的「仅 Bellnote 账本」范围）。
 *
 * 本轮范围如实说明：
 *  - 已实现：仅 Bellnote 账本；新建/加入同步空间；配对码；离线 .bnsync 导出/导入（预览→确认）；
 *    经 ntfy 专用随机主题的端到端加密同步；版本向量因果合并；冲突「不自动选边、保留全部版本」。
 *  - 未实现：系统日历全部待办范围（UI 保留原选项，选择时明确提示未适配）；冲突逐条选择页。
 *
 * 本机账本 = 现有 TodoLedger（todo_ledger），远程落账复用已审查的 TodoOps（写日历 + 账本 + pending 重试）。
 * 同步版本存 Preferences('bellnote_sync') 的 JSON；停用只清本文件，账本/日历不动。
 * 任何日志/异常都不带标题、备注、钥匙、主题。
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { loadLedger } from '../data/TodoLedger';
import { LedgerEntry } from '../model/ReconcileModel';
import { TodoItem, REPEAT_LABELS } from '../model/TodoModel';
import {
  addTodoWithLedgerCore, updateTodoWithLedgerCore, deleteTodoWithLedgerCore, recoverPendingTodoOpsCore
} from '../data/TodoOps';
import { SYNC_GATE } from './SyncGate';
import { registerAutoSyncRunner } from './SyncAuto';
import {
  SyncFormatException, SyncVersion, TodoContent, KIND_BELLNOTE, KIND_CALENDAR, MAX_VERSIONS,
  NTFY_DEFAULT, checkEndpoint, newSyncId, validateContent, validateVersions, SyncLocalException, isHexId, isNum
} from './SyncModels';
import {
  ImportPlan, SyncLedger, TodoOutcome, planImport, sha256Hex
} from './SyncMath';
import {
  decodeSnapshot, encodeSnapshot, encodePairCode, decodePairCode, newSpace, SyncSpace, SCOPE_BELLNOTE,
  SCOPE_ALL_CALENDAR
} from './SyncCodec';
import { decryptPackage, encryptPackage } from './SyncCrypto';
import {
  NtfySyncWire, RemoteSyncTracker, SyncEnvelopeGrouper, TrackerState, WireException, advanceCursor, describeNetError,
  packEnvelope, RemoteMessage
} from './SyncWire';

export { describeNetError };

const PREFS = 'bellnote_sync';

/**
 * syncNow 里唯一可以「当成坏包/旧包安全忽略（markSeen+ignored）」的码：全部来自解密/解压/快照/内容校验。
 * 不在白名单里的 SyncFormatException（如 ledger-read-failed / version-read-failed / pending-unsynced /
 * preview-stale 或未知码）一律按本机错误：error=code、advance=false、不 markSeen、ok=false。
 */
const IGNORABLE_PACKAGE_CODES: string[] = [
  'bad-magic', 'bad-version', 'bad-header', 'bad-length', 'bad-key-or-tampered', 'decrypt-failed',
  'truncated', 'too-large', 'too-many-versions', 'scope-mismatch', 'bad-kind', 'bad-owner', 'bad-location',
  'bad-rrule', 'bad-duration-raw', 'bad-scope', 'corrupt-compressed', 'trailing-bytes', 'bad-order',
  'bad-title', 'bad-start', 'bad-duration', 'bad-note', 'bad-repeat', 'bad-tombstone', 'bad-content',
  'bad-string', 'bad-count', 'bad-boolean', 'bad-vector', 'bad-seq', 'bad-todo-id', 'bad-device-id',
  'duplicate-version', 'version-collision', 'empty-snapshot', 'bad-key', 'bad-nonce', 'bad-space', 'too-large-network',
  'chunk-too-large', 'bad-snapshot-id'
];

// 互斥闸门 SYNC_GATE 已抽到 ./SyncGate，TodoOps / ReconcileEngine 共用同一把（本地写与同步/落账串行）。

// ---- 序号映射：账本行 id（数字） ↔ 同步 todoId（32 hex） ----

class SyncLink {
  todoId: string = '';
  ledgerId: number = 0;
}

class StoredPair {
  d: string = '';
  s: number = 0;
}

class StoredContent {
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
}

class StoredVersion {
  todoId: string = '';
  deviceId: string = '';
  seq: number = 0;
  vector: StoredPair[] = [];
  content: StoredContent = new StoredContent();
}

class BaselineRow {
  todoId: string = '';
  content: StoredContent | null = null;
}

function contentToStored(c: TodoContent): StoredContent {
  const s = new StoredContent();
  s.title = c.title;
  s.startMillis = c.startMillis;
  s.durationMinutes = c.durationMinutes;
  s.note = c.note;
  s.repeat = c.repeat;
  s.present = c.present;
  s.kind = c.kind;
  s.allDay = c.allDay;
  s.location = c.location;
  s.rrule = c.rrule;
  s.durationRaw = c.durationRaw;
  s.readOnly = c.readOnly;
  s.ownerDevice = c.ownerDevice;
  return s;
}

function contentFromStored(s: StoredContent): TodoContent {
  const c = new TodoContent();
  c.title = typeof s.title === 'string' ? s.title : '';
  c.startMillis = typeof s.startMillis === 'number' ? s.startMillis : 0;
  c.durationMinutes = typeof s.durationMinutes === 'number' ? s.durationMinutes : 0;
  c.note = (typeof s.note === 'string') ? s.note : null;
  c.repeat = typeof s.repeat === 'string' ? s.repeat : 'NONE';
  c.present = s.present === true;
  c.kind = typeof s.kind === 'string' ? s.kind : KIND_BELLNOTE;
  c.allDay = s.allDay === true;
  c.location = (typeof s.location === 'string') ? s.location : null;
  c.rrule = (typeof s.rrule === 'string') ? s.rrule : null;
  c.durationRaw = (typeof s.durationRaw === 'string') ? s.durationRaw : null;
  c.readOnly = s.readOnly === true;
  c.ownerDevice = typeof s.ownerDevice === 'string' ? s.ownerDevice : '';
  return c;
}

/** 基线里保存的内容必须是完整的 StoredContent 形状；缺字段/类型不对 = 坏基线（fail-closed）。 */
function checkStoredContent(s: StoredContent): boolean {
  if (s === null || s === undefined || typeof s !== 'object') {
    return false;
  }
  if (typeof s.title !== 'string' || !isNum(s.startMillis) || !isNum(s.durationMinutes) ||
    (s.note !== null && typeof s.note !== 'string') || typeof s.repeat !== 'string' ||
    typeof s.present !== 'boolean' || typeof s.kind !== 'string' || typeof s.allDay !== 'boolean' ||
    (s.location !== null && typeof s.location !== 'string') || (s.rrule !== null && typeof s.rrule !== 'string') ||
    (s.durationRaw !== null && typeof s.durationRaw !== 'string') || typeof s.readOnly !== 'boolean' ||
    typeof s.ownerDevice !== 'string') {
    return false;
  }
  return true;
}

function versionToStored(v: SyncVersion): StoredVersion {
  const s = new StoredVersion();
  s.todoId = v.todoId;
  s.deviceId = v.deviceId;
  s.seq = v.seq;
  s.vector = [];
  v.vector.forEach((x: number, d: string) => {
    const p = new StoredPair();
    p.d = d;
    p.s = x;
    s.vector.push(p);
  });
  s.content = contentToStored(v.content);
  return s;
}

function versionFromStored(s: StoredVersion): SyncVersion {
  const v = new SyncVersion();
  v.todoId = s.todoId;
  v.deviceId = s.deviceId;
  v.seq = s.seq;
  v.vector = new Map<string, number>();
  if (Array.isArray(s.vector)) {
    for (let i = 0; i < s.vector.length; i++) {
      v.vector.set(s.vector[i].d, s.vector[i].s);
    }
  }
  v.content = contentFromStored(s.content);
  return v;
}

const WIRE_BY_LABEL: string[] = ['NONE', 'DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY'];

export function repeatToWire(label: string): string {
  const idx = REPEAT_LABELS.indexOf(label);
  return idx >= 0 ? WIRE_BY_LABEL[idx] : 'NONE';
}

export function repeatFromWire(wire: string): string {
  const idx = WIRE_BY_LABEL.indexOf(wire);
  return idx >= 0 ? REPEAT_LABELS[idx] : REPEAT_LABELS[0];
}

export function contentFromLedger(e: LedgerEntry): TodoContent {
  return TodoContent.forLedger(e.title, Math.floor(e.startMillis), Math.floor(e.durationMinutes),
    e.note.length === 0 ? null : e.note, repeatToWire(e.repeat), true);
}

export function itemFromContent(c: TodoContent): TodoItem {
  return new TodoItem('', c.title, c.startMillis, c.durationMinutes, c.note === null ? '' : c.note,
    repeatFromWire(c.repeat));
}

export class SyncStatus {
  enabled: boolean = false;
  spaceId: string = '';
  server: string = '';
  versionCount: number = 0;
  conflictCount: number = 0;
  lastResult: string = '';
  lastResultAt: number = 0;
  skippedBootstrap: number = 0;
  lastNetSuccessAt: number = 0;
  lastNetError: string = '';
  lastNetSummary: string = '';
  lastNetErrorAt: number = 0;
  scope: string = SCOPE_BELLNOTE;
}

export class NetSyncResult {
  ok: boolean = false;
  added: number = 0;
  changed: number = 0;
  deleted: number = 0;
  conflicts: number = 0;
  received: number = 0;
  sent: number = 0;
  error: string = '';
  /** 已合并但没落进日历/账本的条数（>0 → ok=false、error=apply-partial，会重试）。 */
  calendarFailures: number = 0;
}

export class ExportResult {
  bytes: Uint8Array = new Uint8Array(0);
  versionCount: number = 0;
}

export class ImportInspection {
  bytes: Uint8Array = new Uint8Array(0);
  plan: ImportPlan = new ImportPlan();
}

export class ApplyReport {
  /** 真实落账成功数（materialize 实际写进日历+账本的条数；失败/未写的不计）。 */
  added: number = 0;
  changed: number = 0;
  deleted: number = 0;
  conflicts: number = 0;
  calendarFailures: number = 0;
  /** 合并计划算出来的差异数（仅作展示对照，不能当成功数）。 */
  plannedAdded: number = 0;
  plannedChanged: number = 0;
  plannedDeleted: number = 0;
  plannedConflicts: number = 0;
}

class CapturedLocal {
  versions: SyncVersion[] = [];
  links: SyncLink[] = [];
  baseline: BaselineRow[] = [];
  nextSeq: number = 0;
  skipped: number = 0;
}

export class SyncEngine {
  private ctx: common.UIAbilityContext;

  constructor(ctx: common.UIAbilityContext) {
    this.ctx = ctx;
  }

  private async prefs(): Promise<preferences.Preferences> {
    return await preferences.getPreferences(this.ctx, { name: PREFS });
  }

  private async getStr(p: preferences.Preferences, key: string, def: string): Promise<string> {
    const v = await p.get(key, def);
    return typeof v === 'string' ? v as string : def;
  }

  private async getNum(p: preferences.Preferences, key: string, def: number): Promise<number> {
    const v = await p.get(key, def);
    return typeof v === 'number' ? v as number : def;
  }

  private async getBool(p: preferences.Preferences, key: string, def: boolean): Promise<boolean> {
    const v = await p.get(key, def);
    return typeof v === 'boolean' ? v as boolean : def;
  }

  private async loadVersions(p: preferences.Preferences): Promise<SyncVersion[]> {
    const raw = await this.getStr(p, 'versions_json', '');
    if (raw.length === 0) {
      return [];
    }
    try {
      const arr = JSON.parse(raw) as StoredVersion[];
      if (!Array.isArray(arr)) {
        throw new SyncLocalException('version-read-failed');
      }
      const out: SyncVersion[] = [];
      for (let i = 0; i < arr.length; i++) {
        const s = arr[i];
        if (s === null || s === undefined || typeof s !== 'object' || typeof s.todoId !== 'string' ||
          typeof s.deviceId !== 'string' || !isNum(s.seq) || !Array.isArray(s.vector) || s.content === null ||
          s.content === undefined || typeof s.content !== 'object') {
          throw new SyncLocalException('version-read-failed');
        }
        out.push(versionFromStored(arr[i]));
      }
      const semErr = validateVersions(out);
      if (semErr.length > 0) {
        throw new SyncLocalException('version-read-failed');
      }
      return out;
    } catch (e) {
      if (e instanceof SyncLocalException) {
        throw e as SyncLocalException;
      }
      throw new SyncLocalException('version-read-failed');
    }
  }

  private async saveVersions(p: preferences.Preferences, list: SyncVersion[]): Promise<void> {
    const arr: StoredVersion[] = [];
    for (let i = 0; i < list.length; i++) {
      arr.push(versionToStored(list[i]));
    }
    await p.put('versions_json', JSON.stringify(arr));
  }

  private async loadLinks(p: preferences.Preferences): Promise<SyncLink[]> {
    const raw = await this.getStr(p, 'links_json', '');
    if (raw.length === 0) {
      return [];
    }
    try {
      const arr = JSON.parse(raw) as SyncLink[];
      if (!Array.isArray(arr)) {
        throw new SyncLocalException('links-read-failed');
      }
      const out: SyncLink[] = [];
      for (let i = 0; i < arr.length; i++) {
        const x = arr[i];
        if (x === null || x === undefined || typeof x !== 'object' || typeof x.todoId !== 'string' ||
          !isHexId(x.todoId) || !isNum(x.ledgerId)) {
          throw new SyncLocalException('links-read-failed');
        }
        const link = new SyncLink();
        link.todoId = x.todoId;
        link.ledgerId = x.ledgerId;
        out.push(link);
      }
      return out;
    } catch (e) {
      if (e instanceof SyncLocalException) {
        throw e as SyncLocalException;
      }
      throw new SyncLocalException('links-read-failed');
    }
  }

  private async saveLinks(p: preferences.Preferences, links: SyncLink[]): Promise<void> {
    await p.put('links_json', JSON.stringify(links));
  }

  private async loadBaseline(p: preferences.Preferences): Promise<BaselineRow[]> {
    const raw = await this.getStr(p, 'baseline_json', '');
    if (raw.length === 0) {
      return [];
    }
    try {
      const arr = JSON.parse(raw) as BaselineRow[];
      if (!Array.isArray(arr)) {
        throw new SyncLocalException('baseline-read-failed');
      }
      const out: BaselineRow[] = [];
      for (let i = 0; i < arr.length; i++) {
        const src = arr[i];
        if (src === null || src === undefined || typeof src !== 'object' || typeof src.todoId !== 'string' ||
          !isHexId(src.todoId)) {
          throw new SyncLocalException('baseline-read-failed');
        }
        if (src.content !== null && !checkStoredContent(src.content)) {
          throw new SyncLocalException('baseline-read-failed');
        }
        const r = new BaselineRow();
        r.todoId = src.todoId;
        r.content = src.content === null ? null : src.content;
        out.push(r);
      }
      return out;
    } catch (e) {
      if (e instanceof SyncLocalException) {
        throw e as SyncLocalException;
      }
      throw new SyncLocalException('baseline-read-failed');
    }
  }

  private async saveBaseline(p: preferences.Preferences, rows: BaselineRow[]): Promise<void> {
    await p.put('baseline_json', JSON.stringify(rows));
  }

  private async loadSpace(p: preferences.Preferences): Promise<SyncSpace | null> {
    const enabled = await this.getBool(p, 'enabled', false);
    if (!enabled) {
      return null;
    }
    const server = await this.getStr(p, 'server', '');
    const spaceId = await this.getStr(p, 'space_id', '');
    const topic = await this.getStr(p, 'topic', '');
    const key = await this.getStr(p, 'key_b64', '');
    if (server.length === 0 || spaceId.length === 0 || topic.length === 0 || key.length === 0) {
      return null;
    }
    const s = new SyncSpace();
    s.server = server;
    s.spaceId = spaceId;
    s.topic = topic;
    s.keyBase64 = key;
    s.scope = await this.getStr(p, 'scope', SCOPE_BELLNOTE);
    return s;
  }

  private async setLastResult(p: preferences.Preferences, text: string, at: number): Promise<void> {
    await p.put('last_result', text);
    await p.put('last_result_at', at);
  }

  async status(): Promise<SyncStatus> {
    const p = await this.prefs();
    const st = new SyncStatus();
    const space = await this.loadSpace(p);
    const versions = await this.loadVersions(p);
    const ledger = new SyncLedger(versions);
    st.enabled = space !== null;
    st.spaceId = space === null ? '' : space.spaceId;
    st.server = space === null ? '' : space.server;
    st.versionCount = versions.length;
    st.conflictCount = ledger.conflicts().length;
    st.lastResult = await this.getStr(p, 'last_result', '');
    st.lastResultAt = await this.getNum(p, 'last_result_at', 0);
    st.skippedBootstrap = Math.max(0, Math.floor(await this.getNum(p, 'skipped_bootstrap', 0)));
    st.lastNetSuccessAt = await this.getNum(p, 'net_last_success_at', 0);
    st.lastNetError = await this.getStr(p, 'net_last_error', '');
    st.lastNetSummary = await this.getStr(p, 'net_last_summary', '');
    st.lastNetErrorAt = await this.getNum(p, 'net_last_error_at', 0);
    st.scope = await this.getStr(p, 'scope', SCOPE_BELLNOTE);
    await p.put('cached_conflicts', st.conflictCount);
    await p.flush();
    return st;
  }

  async pairCode(): Promise<string> {
    const p = await this.prefs();
    const space = await this.loadSpace(p);
    if (space === null) {
      return '';
    }
    try {
      return encodePairCode(space);
    } catch (e) {
      return '';
    }
  }

  /** 自动同步 runner 用：同步是否已开启（读偏好，不做别的）。 */
  async isEnabled(): Promise<boolean> {
    const p = await this.prefs();
    return await this.getBool(p, 'enabled', false);
  }

  private async resetStaging(p: preferences.Preferences): Promise<void> {
    await p.put('versions_json', '');
    await p.put('links_json', '');
    await p.put('baseline_json', '');
    await p.put('published_digest', '');
    await p.put('last_published_at', 0);
    await p.put('last_fetch_seconds', 0);
    await p.put('seen_snapshots', '');
    await p.put('backfill_pending', false);
    await p.put('net_last_success_at', 0);
    await p.put('net_last_error', '');
    await p.put('net_last_error_at', 0);
    await p.put('net_last_summary', '');
    await p.put('cached_conflicts', 0);
    await p.put('next_seq', 0);
  }

  /**
   * 首次建/加入空间：账本里每条现有待办各生成第一条版本（本机分支）；
   * 字段不合法（如标题为空/时长异常）的跳过并计数，绝不截断改内容。
   */
  private async bootstrapVersions(p: preferences.Preferences, deviceId: string): Promise<number> {
    const ledger = await loadLedger(this.ctx);
    if (ledger === null) {
      throw new SyncLocalException('ledger-read-failed');
    }
    const versions: SyncVersion[] = [];
    const links: SyncLink[] = [];
    const baseline: BaselineRow[] = [];
    let seq = 0;
    let skipped = 0;
    const now = Date.now();
    for (let i = 0; i < ledger.length; i++) {
      const e = ledger[i];
      const content = contentFromLedger(e);
      if (validateContent(content).length > 0) {
        skipped++;
        continue;
      }
      seq++;
      const v = new SyncVersion();
      v.todoId = newSyncId();
      v.deviceId = deviceId;
      v.seq = seq;
      v.vector = new Map<string, number>();
      v.vector.set(deviceId, seq);
      v.content = content;
      versions.push(v);
      const link = new SyncLink();
      link.todoId = v.todoId;
      link.ledgerId = e.id;
      links.push(link);
      const row = new BaselineRow();
      row.todoId = v.todoId;
      row.content = contentToStored(content);
      baseline.push(row);
    }
    await this.saveVersions(p, versions);
    await this.saveLinks(p, links);
    await this.saveBaseline(p, baseline);
    await p.put('next_seq', seq);
    await p.put('skipped_bootstrap', skipped);
    await p.put('cached_conflicts', 0);
    await this.setLastResult(p, 'bootstrap', now);
    return skipped;
  }

  async createSpace(serverInput: string, scope: string): Promise<void> {
    const release = await SYNC_GATE.acquire();
    try {
      await this.createSpaceLocked(serverInput, scope);
    } finally {
      release();
    }
  }

  private async createSpaceLocked(serverInput: string, scope: string): Promise<void> {
    const p = await this.prefs();
    if (await this.getBool(p, 'enabled', false)) {
      throw new SyncFormatException('already-enabled');
    }
    await this.recoverPending();
    if (scope === SCOPE_ALL_CALENDAR) {
      throw new SyncFormatException('calendar-unsupported');
    }
    const check = checkEndpoint(serverInput);
    if (!check.ok) {
      throw new SyncFormatException('bad-server');
    }
    const space = newSpace(check.normalized, SCOPE_BELLNOTE);
    await p.clear();
    await this.resetStaging(p);
    await p.put('enabled', true);
    await p.put('server', space.server);
    await p.put('space_id', space.spaceId);
    await p.put('topic', space.topic);
    await p.put('key_b64', space.keyBase64);
    await p.put('scope', space.scope);
    const deviceId = newSyncId();
    await p.put('device_id', deviceId);
    await p.flush();
    try {
      await this.bootstrapVersions(p, deviceId);
    } catch (e) {
      // 读账本失败：把刚写进去的配置清掉，保持「未开启」，不留下半配置
      await p.clear();
      await p.flush();
      if (e instanceof SyncFormatException) {
        throw e as SyncFormatException;
      }
      throw new SyncLocalException('ledger-read-failed');
    }
    await this.setLastResult(p, '已新建同步空间', Date.now());
    await p.flush();
  }

  async joinSpace(rawCode: string): Promise<void> {
    const release = await SYNC_GATE.acquire();
    try {
      await this.joinSpaceLocked(rawCode);
    } finally {
      release();
    }
  }

  private async joinSpaceLocked(rawCode: string): Promise<void> {
    const p = await this.prefs();
    if (await this.getBool(p, 'enabled', false)) {
      throw new SyncFormatException('already-enabled');
    }
    await this.recoverPending();
    const space = decodePairCode(rawCode);
    if (space.scope === SCOPE_ALL_CALENDAR) {
      throw new SyncFormatException('calendar-unsupported');
    }
    const deviceId = newSyncId();
    await p.clear();
    await this.resetStaging(p);
    await p.put('enabled', true);
    await p.put('server', space.server);
    await p.put('space_id', space.spaceId);
    await p.put('topic', space.topic);
    await p.put('key_b64', space.keyBase64);
    await p.put('scope', space.scope);
    await p.put('device_id', deviceId);
    await p.flush();
    try {
      await this.bootstrapVersions(p, deviceId);
    } catch (e) {
      await p.clear();
      await p.flush();
      if (e instanceof SyncFormatException) {
        throw e as SyncFormatException;
      }
      throw new SyncLocalException('ledger-read-failed');
    }
    await this.setLastResult(p, '已加入同步空间', Date.now());
    await p.flush();
  }

  /** 停用：只清同步配置/钥匙/版本/映射暂存，账本与系统日历不动。 */
  async disable(): Promise<void> {
    const release = await SYNC_GATE.acquire();
    try {
      await this.disableLocked();
    } finally {
      release();
    }
  }

  /** 在闸门内执行：此时所有在途同步/导入/导出都已结束（FIFO 互斥），停用后不会再有在途写盘。 */
  private async disableLocked(): Promise<void> {
    const p = await this.prefs();
    await p.clear();
    await p.flush();
  }

  /**
   * 同步入口统一前置：先把 TodoOps 里上一轮没收尾的 pending 收掉；收不完/读不出 → 整轮拒绝（pending-unsynced）。
   * 否则旧 pending 的收尾会把已应用的远端改动盖回去。
   */
  private async recoverPending(): Promise<void> {
    let recOk = false;
    let remaining = -1;
    try {
      const rec = await recoverPendingTodoOpsCore(this.ctx);
      recOk = rec.ok;
      remaining = rec.remaining;
    } catch (e) {
      recOk = false;
      remaining = -1;
    }
    if (!recOk || remaining > 0) {
      throw new SyncLocalException('pending-unsynced');
    }
  }

  /**
   * 在交换前把「本机账本相对上次已落账状态（baseline）的改动」写成本机新版本：
   * 新增 → 新 todoId 版本；改内容 → 覆盖当前 heads 的新版本；删除 → 墓碑版本。
   * 冲突未决的 todoId 一律不捕捉（不替用户选边）；baseline 缺失的条目不猜。
   */
  private async captureLocal(p: preferences.Preferences): Promise<CapturedLocal> {
    const out = new CapturedLocal();
    await this.recoverPending();
    const versions = await this.loadVersions(p);
    const links = await this.loadLinks(p);
    const baseline = await this.loadBaseline(p);
    const ledger = await loadLedger(this.ctx);
    if (ledger === null) {
      throw new SyncLocalException('ledger-read-failed');
    }
    const deviceId = await this.getStr(p, 'device_id', '');
    if (!/^[0-9a-f]{32}$/.test(deviceId)) {
      throw new SyncLocalException('sync-not-ready');
    }
    let nextSeq = Math.floor(await this.getNum(p, 'next_seq', 0));
    const sl = new SyncLedger(versions);
    const ledgerById = new Map<number, LedgerEntry>();
    for (let i = 0; i < ledger.length; i++) {
      ledgerById.set(ledger[i].id, ledger[i]);
    }
    const linkByTodo = new Map<string, SyncLink>();
    const linkedLedgerIds = new Set<number>();
    for (let i = 0; i < links.length; i++) {
      linkByTodo.set(links[i].todoId, links[i]);
      linkedLedgerIds.add(links[i].ledgerId);
    }
    const baseByTodo = new Map<string, BaselineRow>();
    for (let i = 0; i < baseline.length; i++) {
      baseByTodo.set(baseline[i].todoId, baseline[i]);
    }
    const outLinks: SyncLink[] = [];
    const outBase: BaselineRow[] = [];
    // 1) 已有链接：看 baseline → 当前账本 是否变过
    for (let i = 0; i < links.length; i++) {
      const link = links[i];
      const outcome = sl.outcome(link.todoId);
      const baseRow = baseByTodo.get(link.todoId);
      const expected = (baseRow !== undefined && baseRow.content !== null) ? contentFromStored(baseRow.content) : null;
      const entry = ledgerById.get(link.ledgerId);
      const current = entry === undefined ? null : contentFromLedger(entry);
      if (outcome.conflict) {
        // 冲突未决：不捕捉本机改动、不覆盖账本、不动 baseline
        outLinks.push(link);
        if (baseRow !== undefined) {
          outBase.push(baseRow);
        }
        continue;
      }
      if (baseRow === undefined) {
        // 没有落账基线（不该出现）：不把它当本地改动
        outLinks.push(link);
        continue;
      }
      if (expected === null && current === null) {
        outLinks.push(link);
        outBase.push(baseRow);
        continue;
      }
      if (expected !== null && current !== null && expected.sameAs(current)) {
        outLinks.push(link);
        outBase.push(baseRow);
        continue;
      }
      // 有变化：根据当前账本内容生成新版本
      if (current !== null) {
        if (validateContent(current).length > 0) {
          // 不合法的本地内容不能进版本：保留原状，不推进 baseline（下次仍会重新判断）
          outLinks.push(link);
          outBase.push(baseRow);
          continue;
        }
        nextSeq++;
        sl.localVersion(link.todoId, current, deviceId, nextSeq);
        const row = new BaselineRow();
        row.todoId = link.todoId;
        row.content = contentToStored(current);
        outBase.push(row);
        outLinks.push(link);
      } else {
        // 本机删了：生成墓碑版本（保留原字段）；链接先留着，落账时再清
        const oldContent = expected !== null ? expected : (outcome.content !== null ? outcome.content : null);
        if (oldContent !== null) {
          nextSeq++;
          sl.localVersion(link.todoId, TodoContent.tombstoneOf(oldContent), deviceId, nextSeq);
        }
        const empty = new BaselineRow();
        empty.todoId = link.todoId;
        empty.content = null;
        outBase.push(empty);
        // 删除后不再需要链接；下一次 outcome 会把它清掉
      }
    }
    // 2) 账本里没有被链接的新行：当成新待办
    for (let i = 0; i < ledger.length; i++) {
      const e = ledger[i];
      if (linkedLedgerIds.has(e.id)) {
        continue;
      }
      const content = contentFromLedger(e);
      if (validateContent(content).length > 0) {
        out.skipped++;
        continue;
      }
      nextSeq++;
      const todoId = newSyncId();
      sl.localVersion(todoId, content, deviceId, nextSeq);
      const link = new SyncLink();
      link.todoId = todoId;
      link.ledgerId = e.id;
      outLinks.push(link);
      const row = new BaselineRow();
      row.todoId = todoId;
      row.content = contentToStored(content);
      outBase.push(row);
    }
    out.versions = sl.all();
    out.links = outLinks;
    out.baseline = outBase;
    out.nextSeq = nextSeq;
    return out;
  }

  private async commitCapture(p: preferences.Preferences, cap: CapturedLocal, now: number): Promise<void> {
    await this.saveVersions(p, cap.versions);
    await this.saveLinks(p, cap.links);
    await this.saveBaseline(p, cap.baseline);
    await p.put('next_seq', cap.nextSeq);
    await p.put('cached_conflicts', new SyncLedger(cap.versions).conflicts().length);
    await p.put('last_result_at', now);
    await p.flush();
  }

  /**
   * 把合并结论落进本机账本 + 系统日历（复用 TodoOps 的 pending 机制）。只处理未冲突的 outcome。
   * 返回 added/changed/deleted 与写日历失败条数；失败的不推进 baseline，下次再试（不会被误当成本地改动）。
   */
  private async materialize(p: preferences.Preferences, outcomes: TodoOutcome[], links: SyncLink[],
    baseline: BaselineRow[]): Promise<ApplyReport> {
    const rep = new ApplyReport();
    const ledger = await loadLedger(this.ctx);
    if (ledger === null) {
      throw new SyncLocalException('ledger-read-failed');
    }
    const byId = new Map<number, LedgerEntry>();
    for (let i = 0; i < ledger.length; i++) {
      byId.set(ledger[i].id, ledger[i]);
    }
    const linkByTodo = new Map<string, SyncLink>();
    for (let i = 0; i < links.length; i++) {
      linkByTodo.set(links[i].todoId, links[i]);
    }
    const baseByTodo = new Map<string, BaselineRow>();
    for (let i = 0; i < baseline.length; i++) {
      baseByTodo.set(baseline[i].todoId, baseline[i]);
    }
    const removeLinks = new Set<string>();
    for (let i = 0; i < outcomes.length; i++) {
      const o = outcomes[i];
      if (o.conflict) {
        continue;
      }
      if (o.heads.length > 0 && o.heads[0].content.isCalendar()) {
        continue;
      }
      const desired = (o.content !== null && o.content.present) ? o.content.normalized() : null;
      const link = linkByTodo.get(o.todoId);
      const entry = link === undefined ? undefined : byId.get(link.ledgerId);
      if (desired === null) {
        if (entry !== undefined) {
          const r = await deleteTodoWithLedgerCore(this.ctx, entry.eventId, false);
          if (r.ok) {
            rep.deleted++;
            if (link !== undefined) {
              removeLinks.add(link.todoId);
            }
            const row = new BaselineRow();
            row.todoId = o.todoId;
            row.content = null;
            baseByTodo.set(o.todoId, row);
          } else {
            rep.calendarFailures++;
          }
        } else {
          const row = new BaselineRow();
          row.todoId = o.todoId;
          row.content = null;
          baseByTodo.set(o.todoId, row);
        }
        continue;
      }
      if (link !== undefined && entry !== undefined) {
        const current = contentFromLedger(entry);
        if (current.sameAs(desired)) {
          const row = new BaselineRow();
          row.todoId = o.todoId;
          row.content = contentToStored(desired);
          baseByTodo.set(o.todoId, row);
          continue;
        }
        const r = await updateTodoWithLedgerCore(this.ctx, entry.eventId, itemFromContent(desired), '', 'sync', entry.id);
        if (r.ok) {
          rep.changed++;
          const row = new BaselineRow();
          row.todoId = o.todoId;
          row.content = contentToStored(desired);
          baseByTodo.set(o.todoId, row);
        } else {
          rep.calendarFailures++;
        }
      } else if (link === undefined) {
        const r = await addTodoWithLedgerCore(this.ctx, itemFromContent(desired), '', 'sync', 0);
        if (r.ok) {
          // 找到刚创建的账本行，建链接
          const list = await loadLedger(this.ctx);
          let newId = -1;
          if (list !== null) {
            for (let j = 0; j < list.length; j++) {
              if (list[j].eventId === r.eventId) {
                newId = list[j].id;
                break;
              }
            }
          }
          if (newId >= 0) {
            const nl = new SyncLink();
            nl.todoId = o.todoId;
            nl.ledgerId = newId;
            links.push(nl);
            linkByTodo.set(o.todoId, nl);
            rep.added++;
            const row = new BaselineRow();
            row.todoId = o.todoId;
            row.content = contentToStored(desired);
            baseByTodo.set(o.todoId, row);
          } else {
            rep.calendarFailures++;
          }
        } else {
          rep.calendarFailures++;
        }
      } else {
        // link 存在但账本行不见了（本地刚删？）：按本地删除处理，等 capture 生成墓碑
        if (link !== undefined) {
          removeLinks.add(link.todoId);
        }
      }
    }
    const keptLinks: SyncLink[] = [];
    for (let i = 0; i < links.length; i++) {
      if (!removeLinks.has(links[i].todoId)) {
        keptLinks.push(links[i]);
      }
    }
    const baseOut: BaselineRow[] = [];
    baseByTodo.forEach((v: BaselineRow) => {
      baseOut.push(v);
    });
    await this.saveLinks(p, keptLinks);
    await this.saveBaseline(p, baseOut);
    await p.flush();
    return rep;
  }

  /** 打开同步页时的幂等补齐：先捕捉本地改动，再把当前结论落账（含上次失败的写日历重试）。 */
  async recoverAll(): Promise<void> {
    const release = await SYNC_GATE.acquire();
    try {
      await this.recoverAllLocked();
    } finally {
      release();
    }
  }

  private async recoverAllLocked(): Promise<void> {
    const p = await this.prefs();
    const space = await this.loadSpace(p);
    if (space === null) {
      return;
    }
    const cap = await this.captureLocal(p);
    const now = Date.now();
    await this.saveVersions(p, cap.versions);
    await this.saveLinks(p, cap.links);
    await this.saveBaseline(p, cap.baseline);
    await p.put('next_seq', cap.nextSeq);
    const sl = new SyncLedger(cap.versions);
    await this.recoverPending();
    const rep = await this.materialize(p, sl.outcomes(), cap.links, cap.baseline);
    let pendingLeft = false;
    try {
      const rec = await recoverPendingTodoOpsCore(this.ctx);
      pendingLeft = !rec.ok || rec.remaining > 0;
    } catch (e) {
      pendingLeft = true;
    }
    if (pendingLeft) {
      rep.calendarFailures += 1;
    }
    await p.put('cached_conflicts', sl.conflicts().length);
    if (rep.added + rep.changed + rep.deleted > 0 || rep.calendarFailures > 0) {
      await p.put('last_result', '同步落账：新增 ' + rep.added + ' / 修改 ' + rep.changed +
        ' / 删除 ' + rep.deleted + ' / 冲突 ' + sl.conflicts().length +
        (rep.calendarFailures > 0 ? '；' + rep.calendarFailures + ' 条没写进日历/账本，会重试' : ''));
      await p.put('last_result_at', now);
    }
    await p.flush();
  }

  /** 「处理冲突」页列条目用：当前所有冲突结论（只读版本；不改任何数据）。 */
  async conflictOutcomes(): Promise<TodoOutcome[]> {
    const release = await SYNC_GATE.acquire();
    try {
      const p = await this.prefs();
      const versions = await this.loadVersions(p);
      return new SyncLedger(versions).conflicts();
    } finally {
      release();
    }
  }

  /**
   * 「处理冲突」页选一个版本并确认：对齐 Android SyncEngine.resolveConflict。
   * 仍冲突 → 用本机新 seq 生成向量覆盖所有旧分支的新版本（内容 = 所选 head），写回版本/链接/基线，
   * 再 materialize 到本机账本+日历（走 TodoOps Core，持同一把 SYNC_GATE）。
   * 返回 false = 这个冲突已经处理过了（这条已不冲突/不存在）；成功 true；落账失败抛 apply-partial。
   */
  async resolveConflict(todoId: string, chosenKey: string): Promise<boolean> {
    const release = await SYNC_GATE.acquire();
    try {
      return await this.resolveConflictLocked(todoId, chosenKey);
    } finally {
      release();
    }
  }

  private async resolveConflictLocked(todoId: string, chosenKey: string): Promise<boolean> {
    const p = await this.prefs();
    const space = await this.loadSpace(p);
    if (space === null) {
      throw new SyncFormatException('not-enabled');
    }
    await this.recoverPending();
    const cap = await this.captureLocal(p);
    const deviceId = await this.getStr(p, 'device_id', '');
    if (!isHexId(deviceId)) {
      throw new SyncLocalException('sync-not-ready');
    }
    const ledger = new SyncLedger(cap.versions);
    const outcome = ledger.outcome(todoId);
    if (!outcome.conflict) {
      return false;
    }
    let floor = 0;
    for (let i = 0; i < cap.versions.length; i++) {
      if (cap.versions[i].deviceId === deviceId && cap.versions[i].seq > floor) {
        floor = cap.versions[i].seq;
      }
    }
    const seq = Math.max(cap.nextSeq, floor) + 1;
    ledger.resolve(todoId, chosenKey, deviceId, seq);
    const now = Date.now();
    await this.saveVersions(p, ledger.all());
    await this.saveLinks(p, cap.links);
    await this.saveBaseline(p, cap.baseline);
    await p.put('next_seq', seq);
    await p.put('cached_conflicts', ledger.conflicts().length);
    await p.flush();
    const rep = await this.materialize(p, [ledger.outcome(todoId)], cap.links, cap.baseline);
    let pendingLeft = false;
    try {
      const rec = await recoverPendingTodoOpsCore(this.ctx);
      pendingLeft = !rec.ok || rec.remaining > 0;
    } catch (e) {
      pendingLeft = true;
    }
    if (pendingLeft) {
      rep.calendarFailures += 1;
    }
    await p.put('cached_conflicts', ledger.conflicts().length);
    let text = '已选定冲突版本，并生成覆盖所有旧分支的新版本';
    if (rep.calendarFailures > 0) {
      text += '；' + rep.calendarFailures + ' 条没写进日历/账本，会重试';
    }
    await this.setLastResult(p, text, now);
    await p.flush();
    if (rep.calendarFailures > 0) {
      throw new SyncLocalException('apply-partial');
    }
    return true;
  }

  async exportPackage(): Promise<ExportResult> {
    const release = await SYNC_GATE.acquire();
    try {
      return await this.exportPackageLocked();
    } finally {
      release();
    }
  }

  private async exportPackageLocked(): Promise<ExportResult> {
    const p = await this.prefs();
    const space = await this.loadSpace(p);
    if (space === null) {
      throw new SyncFormatException('not-enabled');
    }
    const cap = await this.captureLocal(p);
    const now = Date.now();
    await this.commitCapture(p, cap, now);
    if (cap.versions.length >= MAX_VERSIONS) {
      throw new SyncFormatException('too-many-versions');
    }
    const snapshot = encodeSnapshot(cap.versions);
    const encrypted = await encryptPackage(snapshot, space.keyBytes());
    await this.setLastResult(p, '已导出同步包：' + cap.versions.length + ' 个版本，' + encrypted.length + ' 字节', now);
    await p.flush();
    const r = new ExportResult();
    r.bytes = encrypted;
    r.versionCount = cap.versions.length;
    return r;
  }

  /** 只读预览：解密 → 解快照 → 合并计划 →（不落任何数据）。确认时重算并比对指纹。 */
  async inspectImport(packageBytes: Uint8Array): Promise<ImportInspection> {
    const release = await SYNC_GATE.acquire();
    try {
      return await this.inspectImportLocked(packageBytes);
    } finally {
      release();
    }
  }

  private async inspectImportLocked(packageBytes: Uint8Array): Promise<ImportInspection> {
    const p = await this.prefs();
    const space = await this.loadSpace(p);
    if (space === null) {
      throw new SyncFormatException('not-enabled');
    }
    const snapshot = await decryptPackage(packageBytes, space.keyBytes());
    const incoming = decodeSnapshot(snapshot);
    for (let i = 0; i < incoming.length; i++) {
      if (incoming[i].content.kind === KIND_CALENDAR) {
        throw new SyncFormatException('scope-mismatch');
      }
    }
    const cap = await this.captureLocal(p);
    await this.commitCapture(p, cap, Date.now());
    const deviceId = await this.getStr(p, 'device_id', '');
    const ledger = await loadLedger(this.ctx);
    if (ledger === null) {
      throw new SyncLocalException('ledger-read-failed');
    }
    const linkByTodo = new Map<string, SyncLink>();
    for (let i = 0; i < cap.links.length; i++) {
      linkByTodo.set(cap.links[i].todoId, cap.links[i]);
    }
    const active = new ActiveList();
    for (let i = 0; i < ledger.length; i++) {
      const e = ledger[i];
      // 用 ledgerId 找所属 todoId（link 里 ledgerId 对应）；找不到说明未链接的新行（已被 capture 成版本）
      let foundTodo = '';
      for (let j = 0; j < cap.links.length; j++) {
        if (cap.links[j].ledgerId === e.id) {
          foundTodo = cap.links[j].todoId;
          break;
        }
      }
      if (foundTodo.length === 0) {
        continue;
      }
      const entry = new ActiveEntry();
      entry.id = foundTodo;
      entry.content = contentFromLedger(e);
      active.items.push(entry);
    }
    const plan = planImport(cap.versions, active.items, incoming, deviceId);
    const insp = new ImportInspection();
    insp.bytes = packageBytes;
    insp.plan = plan;
    return insp;
  }

  /** 确认导入：重读本机 → 重算 → 指纹不同拒绝 preview-stale；相同才写版本/链接/账本。 */
  async applyImport(inspection: ImportInspection): Promise<ApplyReport> {
    const release = await SYNC_GATE.acquire();
    try {
      return await this.applyImportLocked(inspection);
    } finally {
      release();
    }
  }

  private async applyImportLocked(inspection: ImportInspection): Promise<ApplyReport> {
    const p = await this.prefs();
    const space = await this.loadSpace(p);
    if (space === null) {
      throw new SyncFormatException('not-enabled');
    }
    const fresh = await this.inspectImportLocked(inspection.bytes);
    if (fresh.plan.fingerprint !== inspection.plan.fingerprint) {
      throw new SyncFormatException('preview-stale');
    }
    const plan = fresh.plan;
    const deviceId = await this.getStr(p, 'device_id', '');
    const cap = await this.captureLocal(p);
    let links = cap.links;
    const baseline = cap.baseline;
    // rekey：本机链接的 todoId 改成规范 id
    plan.rekeys.forEach((to: string, from: string) => {
      for (let i = 0; i < links.length; i++) {
        if (links[i].todoId === from) {
          const nl = new SyncLink();
          nl.todoId = to;
          nl.ledgerId = links[i].ledgerId;
          links[i] = nl;
        }
      }
      for (let i = 0; i < baseline.length; i++) {
        if (baseline[i].todoId === from) {
          const nb = new BaselineRow();
          nb.todoId = to;
          nb.content = baseline[i].content;
          baseline[i] = nb;
        }
      }
    });
    await this.saveVersions(p, plan.mergedVersions);
    await this.saveLinks(p, links);
    await p.put('next_seq', cap.nextSeq);
    await p.flush();
    const merged = new SyncLedger(plan.mergedVersions);
    await this.recoverPending();
    const rep = await this.materialize(p, plan.outcomes, links, baseline);
    let pendingLeft = false;
    try {
      const rec = await recoverPendingTodoOpsCore(this.ctx);
      pendingLeft = !rec.ok || rec.remaining > 0;
    } catch (e) {
      pendingLeft = true;
    }
    if (pendingLeft) {
      rep.calendarFailures += 1;
    }
    const d = plan.diff;
    rep.plannedAdded = d.added;
    rep.plannedChanged = d.changed;
    rep.plannedDeleted = d.deleted;
    rep.plannedConflicts = d.conflicts;
    rep.conflicts = d.conflicts;
    await p.put('cached_conflicts', merged.conflicts().length);
    let resultText = '导入：新增 ' + rep.added + ' / 修改 ' + rep.changed + ' / 删除 ' + rep.deleted +
      ' / 冲突 ' + d.conflicts;
    if (rep.calendarFailures > 0) {
      resultText += '；' + rep.calendarFailures + ' 条没写进日历/账本，会重试';
    }
    await this.setLastResult(p, resultText, Date.now());
    await p.flush();
    return rep;
  }

  /**
   * 一次联网同步（对齐 Android SyncEngine.syncNow 的主流程）：
   * 捕捉本机改动 → GET 专用主题缓存 → 组包 → 逐个新快照 inspect/apply → 需要时发布整包 → 落游标/摘要。
   * 任何失败如实返回 error 机器码，不写成功摘要。
   */
  async syncNow(): Promise<NetSyncResult> {
    const release = await SYNC_GATE.acquire();
    try {
      return await this.syncNowLocked();
    } finally {
      release();
    }
  }

  /**
   * 一次联网同步（对齐 Android SyncEngine.syncNow 的主流程，持互斥闸门）：
   * 捕捉本机改动 → GET 专用主题缓存 → 组包 → 逐个新快照 inspect/apply → 需要时发布整包 → 落游标/摘要。
   * 错误分类：只有「同步包坏/解密/快照校验/内容校验」类 SyncFormatException 才 markSeen+ignored 继续；
   * 本机错误（SyncLocalException：ledger-read-failed/version-read-failed/links-read-failed/baseline-read-failed/
   * sync-not-ready/pending-unsynced…）与内部异常一律 error=code、游标不前进（advance=false）、ok=false、不 markSeen，下轮重试。
   */
  private async syncNowLocked(): Promise<NetSyncResult> {
    const res = new NetSyncResult();
    const p = await this.prefs();
    const space = await this.loadSpace(p);
    if (space === null) {
      res.error = 'not-enabled';
      return res;
    }
    // 先捕捉本机改动并落盘（失败则整轮失败，不联网）
    try {
      const cap = await this.captureLocal(p);
      await this.commitCapture(p, cap, Date.now());
    } catch (e) {
      const code = e instanceof SyncLocalException ? (e as SyncLocalException).code :
        (e instanceof SyncFormatException ? (e as SyncFormatException).code : 'capture-failed');
      await p.put('net_last_error', code);
      await p.put('net_last_error_at', Date.now());
      await p.flush();
      res.error = code;
      return res;
    }
    const trackerState = new TrackerState();
    trackerState.publishedDigest = await this.getStr(p, 'published_digest', '');
    trackerState.seenIds = (await this.getStr(p, 'seen_snapshots', '')).split(',').filter((s: string) => s.length > 0);
    trackerState.backfillPending = await this.getBool(p, 'backfill_pending', false);
    trackerState.lastPublishedAt = await this.getNum(p, 'last_published_at', 0);
    const tracker = new RemoteSyncTracker(trackerState);
    const wire = new NtfySyncWire(space.server, space.topic);
    // 快照拉取/解密之前：先把本机状态读成版本，避免把本机状态错误拖到收到包之后才发现（也确保 pending 已收尾）。
    try {
      await this.loadVersions(p);
      await this.loadLinks(p);
      await this.loadBaseline(p);
    } catch (e) {
      const code = e instanceof SyncLocalException ? (e as SyncLocalException).code : 'internal-error';
      await p.put('net_last_error', code);
      await p.put('net_last_error_at', Date.now());
      await p.flush();
      res.error = code;
      return res;
    }
    const previousCursor = Math.floor(await this.getNum(p, 'last_fetch_seconds', 0));
    let fetched: RemoteMessage[] = [];
    try {
      fetched = await wire.fetchMessages(previousCursor);
    } catch (e) {
      const code = e instanceof WireException ? (e as WireException).reason : 'net-error';
      await p.put('net_last_error', code);
      await p.put('net_last_error_at', Date.now());
      await p.flush();
      res.error = code;
      return res;
    }

    let error = '';
    let advance = true;
    let received = 0;
    let ignored = 0;
    let applyFailures = 0;
    let publishLines: string[] | null = null;
    let publishDigest = '';
    let publishSnapshotId = '';
    const grouper = new SyncEnvelopeGrouper();
    for (let i = 0; i < fetched.length; i++) {
      grouper.offer(fetched[i].body, fetched[i].timeSeconds);
    }
    let newest = 0;
    for (let i = 0; i < fetched.length; i++) {
      if (fetched[i].timeSeconds > newest) {
        newest = fetched[i].timeSeconds;
      }
    }
    if (newest > 600) {
      grouper.dropPendingOlderThan(newest - 600);
    }
    const done = grouper.completedSnapshots();
    for (let i = 0; i < done.length; i++) {
      const snapId = done[i];
      const pkg = grouper.completedBytes(snapId);
      if (pkg === null) {
        continue;
      }
      // 第一段：只可能是「包坏/解密/解压/快照校验」类失败 → 可安全忽略；本机异常（如 crypto 内部错误）则整轮失败。
      let snapshot: Uint8Array;
      try {
        snapshot = await decryptPackage(pkg, space.keyBytes());
      } catch (e) {
        if (e instanceof SyncFormatException && !(e instanceof SyncLocalException) &&
          IGNORABLE_PACKAGE_CODES.indexOf((e as SyncFormatException).code) >= 0) {
          if (tracker.isNew(snapId)) {
            tracker.markSeen(snapId);
            ignored++;
          }
          continue;
        }
        error = e instanceof SyncFormatException ? (e as SyncFormatException).code : 'internal-error';
        advance = false;
        break;
      }
      if (!tracker.isNew(snapId)) {
        continue;
      }
      const snapDigest = sha256Hex(snapshot);
      // 第二段：inspect/apply。SyncFormatException（非 SyncLocalException）= 包内容校验不过 → 记 seen+忽略；
      // SyncLocalException / 其它异常 = 本机错误 → 不 markSeen、不前进游标、整轮失败。
      try {
        const insp = await this.inspectImportLocked(pkg);
        const rep = await this.applyImportLocked(insp);
        res.added += rep.added;
        res.changed += rep.changed;
        res.deleted += rep.deleted;
        applyFailures += rep.calendarFailures;
        received++;
        tracker.markSeen(snapId);
        const cur = await this.loadVersions(p);
        tracker.onIncomingApplied(snapDigest, sha256Hex(encodeSnapshot(cur)));
      } catch (e) {
        if (e instanceof SyncLocalException) {
          error = (e as SyncLocalException).code;
          advance = false;
          break;
        }
        if (e instanceof SyncFormatException) {
          const code = (e as SyncFormatException).code;
          if (code === 'preview-stale') {
            error = 'sync-stale';
            advance = false;
            break;
          }
          if (IGNORABLE_PACKAGE_CODES.indexOf(code) < 0) {
            // 白名单之外（本机/未知校验码）一律 fail-closed：不 markSeen、不前进游标、ok=false，下轮重试
            error = code;
            advance = false;
            break;
          }
          tracker.markSeen(snapId);
          ignored++;
          continue;
        }
        error = 'internal-error';
        advance = false;
        break;
      }
    }
    const pendingChunkTime = grouper.pendingMinTimeSeconds();
    let localVersions: SyncVersion[] = [];
    let localDigest = '';
    if (error.length === 0) {
      try {
        localVersions = await this.loadVersions(p);
        localDigest = sha256Hex(encodeSnapshot(localVersions));
      } catch (e) {
        error = e instanceof SyncLocalException ? (e as SyncLocalException).code : 'internal-error';
        advance = false;
      }
    }
    if (error.length === 0 && tracker.shouldPublish(localDigest, Date.now())) {
      try {
        const snapshot = encodeSnapshot(localVersions);
        const encrypted = await encryptPackage(snapshot, space.keyBytes());
        const snapshotId = newSyncId();
        publishLines = packEnvelope(encrypted, snapshotId);
        publishDigest = localDigest;
        publishSnapshotId = snapshotId;
      } catch (e) {
        if (e instanceof SyncFormatException) {
          error = (e as SyncFormatException).code;
        } else {
          error = 'encrypt-failed';
        }
      }
    }
    await this.persistTracker(p, tracker);
    if (advance) {
      let nextCursor = advanceCursor(previousCursor, fetched);
      if (pendingChunkTime > 0) {
        nextCursor = previousCursor > 0 ? Math.min(nextCursor, Math.max(previousCursor, pendingChunkTime)) :
          Math.min(nextCursor, pendingChunkTime);
      }
      if (nextCursor > previousCursor) {
        await p.put('last_fetch_seconds', nextCursor);
      }
    }
    await p.flush();

    if (error === 'not-enabled') {
      res.error = error;
      return res;
    }
    if (error.length === 0 && publishLines !== null) {
      let allOk = true;
      for (let i = 0; i < publishLines.length; i++) {
        const okOne = await wire.publish(publishLines[i]);
        if (!okOne) {
          allOk = false;
          break;
        }
      }
      if (allOk) {
        tracker.onPublished(publishDigest, publishSnapshotId, Date.now());
        await this.persistTracker(p, tracker);
        await p.flush();
        res.sent = 1;
      } else {
        error = 'publish-failed';
      }
    }
    let conflicts = 0;
    try {
      const finalVersions = await this.loadVersions(p);
      conflicts = new SyncLedger(finalVersions).conflicts().length;
    } catch (e) {
      if (error.length === 0) {
        error = e instanceof SyncLocalException ? (e as SyncLocalException).code : 'internal-error';
      }
    }
    res.conflicts = conflicts;
    res.received = received;
    res.calendarFailures = applyFailures;
    if (error.length === 0 && applyFailures > 0) {
      // 落账部分失败：不能报成功；游标照常由本批完成度决定，下一轮 recoverAll/syncNow 会重试失败的条目。
      error = 'apply-partial';
    }
    if (error.length === 0) {
      await p.put('net_last_success_at', Date.now());
      await p.put('net_last_error', '');
      let summary = '新增 ' + res.added + ' / 修改 ' + res.changed + ' / 删除 ' + res.deleted + ' / 冲突 ' + conflicts;
      if (res.sent > 0) {
        summary += ' · 已发送';
      }
      if (received > 0) {
        summary += ' · 收到 ' + received + ' 份';
      }
      if (ignored > 0) {
        summary += ' · 忽略 ' + ignored + ' 份坏/旧包';
      }
      await p.put('net_last_summary', summary);
      await p.put('cached_conflicts', conflicts);
      await this.setLastResult(p, summary, Date.now());
      res.ok = true;
    } else {
      await p.put('net_last_error', error);
      await p.put('net_last_error_at', Date.now());
      await p.put('cached_conflicts', conflicts);
      if (error === 'apply-partial') {
        // 已应用的部分照实记摘要，但要写明还有 N 条没写进日历/账本、会重试；不算「上次成功」。
        await p.put('net_last_summary', '新增 ' + res.added + ' / 修改 ' + res.changed + ' / 删除 ' + res.deleted +
          ' / 冲突 ' + conflicts + '；' + applyFailures + ' 条没写进日历/账本，会重试');
        await this.setLastResult(p, '新增 ' + res.added + ' / 修改 ' + res.changed + ' / 删除 ' + res.deleted +
          ' / 冲突 ' + conflicts + '；' + applyFailures + ' 条没写进日历/账本，会重试', Date.now());
      }
      res.error = error;
      res.ok = false;
    }
    await p.flush();
    return res;
  }

  private async persistTracker(p: preferences.Preferences, tracker: RemoteSyncTracker): Promise<void> {
    const st = tracker.toState();
    await p.put('published_digest', st.publishedDigest);
    await p.put('last_published_at', st.lastPublishedAt);
    await p.put('seen_snapshots', st.seenIds.join(','));
    await p.put('backfill_pending', st.backfillPending);
  }

}

class ActiveEntry {
  id: string = '';
  content: TodoContent = new TodoContent();
}

class ActiveList {
  items: ActiveEntry[] = [];
}

// ---------------- 设置页摘要 / 错误码人话（对齐 Android SyncEngine.summaryText/userMessage） ----------------

export const SYNC_OFF_SUMMARY = '未开启（默认关闭）。只同步 Bellnote 自己的待办账本；开启时可选「仅 Bellnote」或「系统日历全部待办」（可写日历、今天起未结束；含参会人的只读副本不回写）。不同步日历账号、设置、AI Key、ntfy 收件设置和日志。';

export async function syncSummaryText(ctx: common.UIAbilityContext): Promise<string> {
  try {
    const p = await preferences.getPreferences(ctx, { name: PREFS });
    const enabled = await p.get('enabled', false);
    if (enabled !== true) {
      return SYNC_OFF_SUMMARY;
    }
    const scope = await p.get('scope', SCOPE_BELLNOTE);
    const conflictsRaw = await p.get('cached_conflicts', 0);
    const conflicts = typeof conflictsRaw === 'number' ? conflictsRaw as number : 0;
    const skippedRaw = await p.get('skipped_bootstrap', 0);
    const skipped = typeof skippedRaw === 'number' ? skippedRaw as number : 0;
    let lines = '已开启 · ' + (scope === SCOPE_ALL_CALENDAR ? '系统日历全部待办 + Bellnote 账本' : '仅 Bellnote 账本');
    lines += ' · 联网同步（端到端加密，经 ntfy 专用主题中转）';
    lines += '\n范围：' + (scope === SCOPE_ALL_CALENDAR ? '系统日历全部待办' : '仅 Bellnote') +
      '（改范围须先停用，再重新新建/加入）';
    if (conflicts > 0) {
      lines += '\n冲突待处理 ' + conflicts + ' 条，点开去选';
    }
    if (skipped > 0) {
      lines += '\n有 ' + skipped + ' 条旧待办数据不合法，没纳入同步（点开看处理办法）';
    }
    return lines;
  } catch (e) {
    return '读取同步状态失败，请稍后重试';
  }
}

export function syncUserMessage(code: string): string {
  if (code === 'bad-magic' || code === 'bad-version' || code === 'bad-header' || code === 'bad-length') {
    return '这不是这个版本的 Bellnote 能识别的同步包（魔数/版本不对）';
  }
  if (code === 'bad-key-or-tampered' || code === 'decrypt-failed') {
    return '打不开：钥匙不对，或者同步包被改过 / 坏了';
  }
  if (code === 'truncated') {
    return '文件不完整（被截断了）';
  }
  if (code === 'too-large' || code === 'too-many-versions') {
    return '同步包太大了（超过大小/版本数上限）。可以停用同步后重新新建空间来清掉旧版本历史；本机待办不会丢';
  }
  if (code === 'too-large-network') {
    return '同步包太大（联网上限 64KB），请用离线同步包；本机数据不会丢';
  }
  if (code === 'scope-mismatch') {
    return '这个空间是「仅 Bellnote」范围，包里却带了系统日历记录，已拒绝（没有改动本机数据）';
  }
  if (code === 'bad-kind' || code === 'bad-owner' || code === 'bad-location' || code === 'bad-rrule' ||
    code === 'bad-duration-raw' || code === 'bad-scope') {
    return '同步包里的记录类型/系统日程字段不合法，已拒绝（没有改动本机数据）';
  }
  if (code === 'corrupt-compressed') {
    return '同步包内容坏了（解压失败）';
  }
  if (code === 'trailing-bytes' || code === 'bad-order') {
    return '同步包数据乱序或有重复，已拒绝';
  }
  if (code === 'bad-title' || code === 'bad-start' || code === 'bad-duration' || code === 'bad-note' ||
    code === 'bad-repeat' || code === 'bad-tombstone' || code === 'bad-content' || code === 'bad-string' ||
    code === 'bad-count' || code === 'bad-boolean' || code === 'bad-vector' || code === 'bad-seq' ||
    code === 'bad-todo-id' || code === 'bad-device-id' || code === 'duplicate-version' ||
    code === 'version-collision' || code === 'empty-snapshot') {
    return '同步包里的待办数据不合法，已拒绝（没有改动本机数据）';
  }
  if (code === 'bad-pair-code') {
    return '配对码不对（抄错或少了字符）';
  }
  if (code === 'bad-server') {
    return '服务器地址不对：公网必须 https，只有家里/本机局域网地址才允许 http';
  }
  if (code === 'bad-topic' || code === 'topic-clash') {
    return '这个同步主题不能用（或和现有收待办主题撞了）';
  }
  if (code === 'bad-key' || code === 'bad-nonce') {
    return '钥匙格式不对';
  }
  if (code === 'bad-space') {
    return '空间号不对';
  }
  if (code === 'already-enabled') {
    return '这个手机已经开启同步了，先停用再换新空间';
  }
  if (code === 'not-enabled') {
    return '同步还没开启';
  }
  if (code === 'preview-stale') {
    return '预览之后本机数据又变了，这次没有导入；请重新选一次同步包预览后再确认';
  }
  if (code === 'conflict-pending') {
    return '这条待办有同步冲突还没选，先用「跨设备同步 → 处理冲突」选一个版本';
  }
  if (code === 'invalid-content') {
    return '这条待办的数据不合法，同步版本没写成（本机账本已回滚）';
  }
  if (code === 'version-write-failed' || code === 'version-read-failed') {
    return '同步版本读写失败（本机账本已回滚，请重试）';
  }
  if (code === 'sync-not-ready') {
    return '同步还没准备好（缺设备号），请停用后重新新建 / 加入同步空间';
  }
  if (code === 'bad-choice') {
    return '选中的版本已经不在当前冲突里，请返回后重新选';
  }
  if (code === 'calendar-unsupported') {
    return '「系统日历全部待办」范围这一版还没适配，请先选「仅 Bellnote」';
  }
  if (code === 'ledger-read-failed') {
    return '读本机账本失败，没有改动任何数据，请稍后重试';
  }
  if (code === 'links-read-failed' || code === 'baseline-read-failed') {
    return '本机同步映射/基线数据坏了，本轮没有改任何数据；可停用同步后重新新建/加入同步空间';
  }
  if (code === 'pending-unsynced') {
    return '上次有修改还没收尾，先回首页/对账把那一步完成，再来同步';
  }
  if (code === 'apply-partial') {
    return '同步没完全落账：有内容没写进日历/账本，会重试';
  }
  if (code === 'internal-error') {
    return '同步时本机出了内部错误（本机数据没动），请稍后重试';
  }
  if (code === 'capture-failed') {
    return '整理本机改动失败，没有联网，本机数据没动';
  }
  if (code === 'encrypt-failed') {
    return '加密同步包失败，本机数据没动';
  }
  return '同步包验证失败（' + code + '），没有改动本机数据';
}

// ---------------- 自动同步 runner（SyncAuto 防抖/单飞；这里只提供真正的执行动作） ----------------

registerAutoSyncRunner(async (ctx: common.UIAbilityContext): Promise<boolean> => {
  const engine = new SyncEngine(ctx);
  if (!(await engine.isEnabled())) {
    return false;
  }
  const r = await engine.syncNow();
  return r.ok && (r.added + r.changed + r.deleted) > 0;
});
