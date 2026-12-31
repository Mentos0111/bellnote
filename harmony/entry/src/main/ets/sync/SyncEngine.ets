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
import { acquireAppWrite } from './AppWriteLock';
import { registerAutoSyncRunner } from './SyncAuto';
import {
  SyncFormatException, SyncVersion, TodoContent, KIND_BELLNOTE, KIND_CALENDAR, MAX_VERSIONS,
  NTFY_DEFAULT, checkEndpoint, newSyncId, validateContent, validateVersions, SyncLocalException, isHexId, isNum
} from './SyncModels';
import {
  ImportPlan, SyncLedger, TodoOutcome, planImport, sha256Hex
} from './SyncMath';
import {
  decodeSnapshot, decodeSnapshotWithDoc, encodeSnapshot, encodePairCode, decodePairCode, newSpace, rotateSpace,
  SyncSpace, SCOPE_BELLNOTE, SCOPE_ALL_CALENDAR
} from './SyncCodec';
import {
  SpaceDoc, SpaceDevice, EventMeta, EventSyncPolicy, SpaceDocCodec, SpaceDocMerge, SyncAccessRules,
  SyncVisibility, SyncDocMergeEngine, SyncSpaceName, SyncDeviceName, ROLE_OWNER, ROLE_ADMIN, ROLE_PENDING,
  ROLE_MEMBER, roleLabel, allDevicesPolicy
} from './SpaceDoc';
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

// 互斥：本进程 SYNC_GATE + 跨进程 app_write.lock（sync/AppWriteLock，B2 返工后与 TodoOps/ReconcileEngine 全部公开写入口共用）。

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
    e.note.length === 0 ? null : e.note, repeatToWire(e.repeat), true, e.allDay);
}

export function itemFromContent(c: TodoContent): TodoItem {
  return new TodoItem('', c.title, c.startMillis, c.durationMinutes, c.note === null ? '' : c.note,
    repeatFromWire(c.repeat), c.allDay);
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
  spaceName: string = '';
  role: string = ROLE_PENDING;
  ownerDevice: string = '';
  myDeviceId: string = '';
  myDeviceName: string = '';
  devices: SpaceDevice[] = [];
  leftDevices: string[] = [];
  epoch: number = 0;
  legacyClaim: boolean = false;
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
  /** 合并后要落盘的空间文档（v1/v2 旧包也 merge 出本机文档）。 */
  doc: SpaceDoc | null = null;
  /** 合并后本机不再可见、需要清掉本机副本的 todoId（非创建者）。 */
  hiddenTodoIds: string[] = [];
}

/** 编辑页读某条待办的同步设置。 */
export class EventPolicyInfo {
  syncEnabled: boolean = false;
  role: string = ROLE_PENDING;
  todoId: string = '';
  enabled: boolean = false;
  /** null = 全部设备；非 null = 指定设备 id 列表（启用时才有效）。 */
  targets: string[] | null = null;
  canEdit: boolean = false;
  creatorIsMe: boolean = true;
  existsInSpace: boolean = false;
}

/** 空间页读设备/角色/空间名。 */
export class SpaceInfo {
  enabled: boolean = false;
  name: string = '';
  role: string = ROLE_PENDING;
  myDeviceId: string = '';
  myDeviceName: string = '';
  ownerDevice: string = '';
  epoch: number = 0;
  devices: SpaceDevice[] = [];
  leftDevices: string[] = [];
  pairCode: string = '';
}

class OutgoingBundle {
  versions: SyncVersion[] = [];
  doc: SpaceDoc | null = null;
  bytes: Uint8Array = new Uint8Array(0);
  digest: string = '';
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
    const sn = await this.getStr(p, 'space_name', '');
    s.spaceName = sn.length > 0 ? sn : null;
    s.ownerDevice = await this.getStr(p, 'owner_device', '');
    s.epoch = Math.floor(await this.getNum(p, 'epoch', 0));
    s.revision = Math.max(0, Math.floor(await this.getNum(p, 'space_rev', 0)));
    return s;
  }

  /** 读空间文档（BNDOC1 文本存 Preferences 的 space_doc）。缺失返回 null；坏了 fail-closed。 */
  private async loadDoc(p: preferences.Preferences): Promise<SpaceDoc | null> {
    const raw = await this.getStr(p, 'space_doc', '');
    if (raw.length === 0) {
      return null;
    }
    const doc = SpaceDocCodec.decode(raw);
    if (doc === null) {
      throw new SyncLocalException('space-doc-read-failed');
    }
    return doc;
  }

  private async saveDoc(p: preferences.Preferences, doc: SpaceDoc): Promise<void> {
    await p.put('space_doc', SpaceDocCodec.encode(doc));
  }

  /**
   * 老空间迁移（幂等）：没有空间文档时，用老版本表造 legacySeed（老已同步事项自动已勾选、名单全部设备、
   * 创建者归域主、空间名「我的空间」），并把空间名/域主/epoch 写进旧空间字段让配对码带上 v3 元数据。
   */
  private async ensureMigratedLocked(p: preferences.Preferences): Promise<SpaceDoc | null> {
    const space = await this.loadSpace(p);
    if (space === null) {
      return null;
    }
    let doc = await this.loadDoc(p);
    if (doc !== null) {
      const storedRev = Math.floor(await this.getNum(p, 'space_rev', -1));
      if (storedRev !== doc.revision) {
        await p.put('space_rev', doc.revision);
      }
      return doc;
    }
    const deviceId = await this.getStr(p, 'device_id', '');
    if (!isHexId(deviceId)) {
      return null;
    }
    const nameRaw = await this.getStr(p, 'device_name', '');
    const name = nameRaw.trim().length > 0 ? nameRaw : '我的设备';
    const now = Date.now();
    doc = SpaceDocMerge.legacySeed(deviceId, name, now);
    const ids: string[] = [];
    try {
      const vs = await this.loadVersions(p);
      for (let i = 0; i < vs.length; i++) {
        ids.push(vs[i].todoId);
      }
    } catch (e) {
      // 老版本表坏了：迁移仍先落名/域主，后续同步入口会按旧逻辑 fail-closed。
    }
    doc = SpaceDocMerge.legacyAutoCheck(doc, ids);
    if (doc.name.trim().length === 0) {
      doc.name = SyncSpaceName.DEFAULT_OLD_SPACE;
    }
    await this.saveDoc(p, doc);
    await p.put('space_name', doc.name);
    await p.put('owner_device', doc.ownerDevice);
    await p.put('epoch', doc.epoch);
    await p.put('space_rev', doc.revision);
    await p.flush();
    return doc;
  }

  /** 供编辑页/同步页在打开前确保旧数据已迁移（幂等）。 */
  async ensureMigrated(): Promise<void> {
    const release = await acquireAppWrite(this.ctx);
    try {
      const p = await this.prefs();
      await this.ensureMigratedLocked(p);
    } finally {
      release();
    }
  }

  /** 公开：当前空间文档（只读副本，UI 用）。 */
  async spaceInfo(): Promise<SpaceInfo> {
    const release = await acquireAppWrite(this.ctx);
    try {
      return await this.spaceInfoLocked();
    } finally {
      release();
    }
  }

  private async spaceInfoLocked(): Promise<SpaceInfo> {
    const info = new SpaceInfo();
    const p = await this.prefs();
    const space = await this.loadSpace(p);
    if (space === null) {
      return info;
    }
    const doc = await this.ensureMigratedLocked(p);
    const deviceId = await this.getStr(p, 'device_id', '');
    info.enabled = true;
    info.myDeviceId = deviceId;
    info.role = doc === null ? ROLE_PENDING : doc.roleOf(deviceId);
    const my = doc === null ? null : doc.device(deviceId);
    info.myDeviceName = my !== null ? my.name : await this.getStr(p, 'device_name', '');
    info.name = doc !== null && doc.name.length > 0 ? doc.name :
      (space.spaceName !== null ? space.spaceName : '');
    info.ownerDevice = doc !== null ? doc.ownerDevice : space.ownerDevice;
    info.epoch = doc !== null ? doc.epoch : space.epoch;
    if (doc !== null) {
      for (let i = 0; i < doc.devices.length; i++) {
        info.devices.push(doc.devices[i].clone());
      }
      doc.leftDevices.forEach((id: string) => {
        info.leftDevices.push(id);
      });
    }
    if (doc !== null && SyncAccessRules.canInvite(info.role)) {
      info.pairCode = await this.encodeFullPairCode(space, doc);
    }
    return info;
  }

  private async encodeFullPairCode(space: SyncSpace, doc: SpaceDoc | null): Promise<string> {
    try {
      const full = new SyncSpace();
      full.server = space.server;
      full.spaceId = space.spaceId;
      full.topic = space.topic;
      full.keyBase64 = space.keyBase64;
      full.scope = space.scope;
      if (doc !== null) {
        full.spaceName = doc.name.length > 0 ? doc.name : SyncSpaceName.DEFAULT_OLD_SPACE;
        full.ownerDevice = doc.ownerDevice;
        full.epoch = doc.epoch;
        full.revision = doc.revision;
      } else {
        full.spaceName = space.spaceName;
        full.ownerDevice = space.ownerDevice;
        full.epoch = space.epoch;
        full.revision = space.revision;
      }
      return encodePairCode(full);
    } catch (e) {
      return '';
    }
  }

  /**
   * 组装要发出去的快照：只含 outgoing 可见版本 + 带本机名字/发布者标记的空间文档。
   * touch=false 用于「状态摘要」：不刷新 lastSyncAt（它每毫秒都变，会把摘要变成永远不相等→每轮都重发）；
   * 真正发布时 touch=true，和 Android stateDigest/publishDoc 的口径一致。
   */
  private buildOutgoing(doc: SpaceDoc | null, versions: SyncVersion[], deviceId: string,
    deviceName: string, now: number, touch: boolean = true): OutgoingBundle {
    const b = new OutgoingBundle();
    let pub: SpaceDoc | null = null;
    if (doc !== null) {
      const touched = doc.touchLocal(deviceId, deviceName, now);
      pub = touch ? touched :
        SpaceDocMerge.copyDoc(touched, touched.devices, touched.events, touched.leftDevices, '');
      pub.publisher = deviceId;
    }
    // 能力判断用「本机已自报支持」的文档；旧版在场时暂缓 bellnote+allDay 版本（与 Android 同规则）。
    b.versions = SyncVisibility.filterBellnoteAllDayOutgoing(pub, versions, deviceId);
    b.doc = pub;
    b.bytes = encodeSnapshot(b.versions, pub);
    // 状态摘要忽略各机自己的 publisher 与 lastSyncAt；实际发布字节 b.bytes 仍带本机 publisher/touch。
    b.digest = this.normalizedDigest(b.versions, pub);
    return b;
  }

  /** 两台设备共用的内容状态摘要：与 Android SyncStateDigest 同口径。 */
  private normalizedDigest(versions: SyncVersion[], doc: SpaceDoc | null): string {
    if (doc === null) {
      return sha256Hex(encodeSnapshot(versions, null));
    }
    const devs: SpaceDevice[] = [];
    for (let i = 0; i < doc.devices.length; i++) {
      const d = doc.devices[i].clone();
      d.lastSyncAt = 0;
      devs.push(d);
    }
    const stable = SpaceDocMerge.copyDoc(doc, devs, doc.events, doc.leftDevices, '');
    return sha256Hex(encodeSnapshot(versions, stable));
  }

  private async setLastResult(p: preferences.Preferences, text: string, at: number): Promise<void> {
    await p.put('last_result', text);
    await p.put('last_result_at', at);
  }

  async status(): Promise<SyncStatus> {
    const p = await this.prefs();
    const st = new SyncStatus();
    const space = await this.loadSpace(p);
    const doc = await this.ensureMigratedLocked(p);
    const deviceId = await this.getStr(p, 'device_id', '');
    const allVersions = await this.loadVersions(p);
    const versions = SyncVisibility.filterLocalVersions(doc, allVersions, deviceId);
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
    st.myDeviceId = deviceId;
    st.role = doc === null ? ROLE_PENDING : doc.roleOf(deviceId);
    st.ownerDevice = doc !== null ? doc.ownerDevice : (space !== null ? space.ownerDevice : '');
    const my = doc === null ? null : doc.device(deviceId);
    const savedName = await this.getStr(p, 'device_name', '');
    st.myDeviceName = my !== null ? my.name : savedName;
    // B6：待分配设备什么都不暴露：空间名 / 设备列表 / 退出设备 / 代数一律清空（对齐 Android）。
    const pending = space !== null && st.role === ROLE_PENDING;
    st.spaceName = pending ? '' :
      (doc !== null ? doc.name : (space !== null && space.spaceName !== null ? space.spaceName : ''));
    st.epoch = pending ? 0 : (doc !== null ? doc.epoch : (space === null ? 0 : space.epoch));
    st.legacyClaim = pending ? false : (doc !== null ? doc.legacyClaim : false);
    if (doc !== null && !pending) {
      for (let i = 0; i < doc.devices.length; i++) {
        st.devices.push(doc.devices[i].clone());
      }
      doc.leftDevices.forEach((id: string) => {
        st.leftDevices.push(id);
      });
    }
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
    const doc = await this.ensureMigratedLocked(p);
    if (doc !== null) {
      const deviceId = await this.getStr(p, 'device_id', '');
      // 待分配不能生成配对码；已分配到角色的任何设备都可以邀请。
      if (!SyncAccessRules.canInvite(doc.roleOf(deviceId))) {
        return '';
      }
    }
    return await this.encodeFullPairCode(space, doc);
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

  async createSpace(serverInput: string, scope: string, spaceName: string = ''): Promise<void> {
    const release = await acquireAppWrite(this.ctx);
    try {
      await this.createSpaceLocked(serverInput, scope, spaceName);
    } finally {
      release();
    }
  }

  private async createSpaceLocked(serverInput: string, scope: string, spaceName: string): Promise<void> {
    const p = await this.prefs();
    if (await this.getBool(p, 'enabled', false)) {
      throw new SyncFormatException('already-enabled');
    }
    await this.recoverPending();
    if (scope === SCOPE_ALL_CALENDAR) {
      throw new SyncFormatException('calendar-unsupported');
    }
    const validName = SyncSpaceName.valid(spaceName);
    if (validName === null) {
      throw new SyncFormatException('bad-space-name');
    }
    const check = checkEndpoint(serverInput);
    if (!check.ok) {
      throw new SyncFormatException('bad-server');
    }
    const deviceId = newSyncId();
    const space = newSpace(check.normalized, SCOPE_BELLNOTE, validName, deviceId, 0);
    await p.clear();
    await this.resetStaging(p);
    await p.put('enabled', true);
    await p.put('server', space.server);
    await p.put('space_id', space.spaceId);
    await p.put('topic', space.topic);
    await p.put('key_b64', space.keyBase64);
    await p.put('scope', space.scope);
    await p.put('device_id', deviceId);
    await p.put('device_name', '我的设备');
    await p.put('space_name', validName);
    await p.put('owner_device', deviceId);
    await p.put('epoch', 0);
    await p.put('space_rev', 0);
    const doc = new SpaceDoc();
    doc.name = validName;
    doc.ownerDevice = deviceId;
    doc.epoch = 0;
    doc.legacyClaim = false;
    const me = new SpaceDevice();
    me.deviceId = deviceId;
    me.name = '我的设备';
    me.role = ROLE_OWNER;
    me.viaLegacy = false;
    me.allDaySync = true;
    doc.devices.push(me);
    await this.saveDoc(p, doc);
    // 新空间：每条事项默认不勾 → 不生成任何同步版本（已有待办保持仅本机）。
    await this.setLastResult(p, '已新建同步空间「' + validName + '」', Date.now());
    await p.flush();
  }

  async joinSpace(rawCode: string): Promise<void> {
    const release = await acquireAppWrite(this.ctx);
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
    await p.put('device_name', '我的设备');
    const legacyCode = !space.hasV3Meta();
    const displayName = space.spaceName !== null ? space.spaceName : SyncSpaceName.UNNAMED_LEGACY_JOIN;
    await p.put('space_name', displayName);
    await p.put('owner_device', space.ownerDevice);
    await p.put('epoch', space.epoch);
    await p.put('space_rev', space.revision);
    const doc = new SpaceDoc();
    doc.name = displayName;
    doc.ownerDevice = space.ownerDevice;
    doc.epoch = space.epoch;
    doc.legacyClaim = legacyCode;
    doc.revision = space.revision;
    const me = new SpaceDevice();
    me.deviceId = deviceId;
    me.name = '我的设备';
    // 规则 G：用旧配对码进来的老设备先当成员（等域主分配）；新码加入先待分配。
    me.role = legacyCode ? ROLE_MEMBER : ROLE_PENDING;
    me.viaLegacy = legacyCode;
    me.allDaySync = true;
    doc.devices.push(me);
    await this.saveDoc(p, doc);
    // 加入时本机已有事项默认不勾（从零开始勾）；旧快照导入时再按老数据迁移。
    await this.setLastResult(p, '已加入同步空间「' + displayName + '」（待分配）', Date.now());
    await p.flush();
  }

  /** 停用：只清同步配置/钥匙/版本/映射暂存，账本与系统日历不动。 */
  async disable(): Promise<void> {
    const release = await acquireAppWrite(this.ctx);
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

  // ---------------- 空间名 / 设备 / 角色 / 换锁（对齐 Android SyncEngine 3.22.1） ----------------

  /** 域主改空间名（1～20 字）。 */
  async renameSpace(rawName: string): Promise<boolean> {
    const release = await acquireAppWrite(this.ctx);
    try {
      const p = await this.prefs();
      if (await this.loadSpace(p) === null) {
        throw new SyncFormatException('not-enabled');
      }
      const doc = await this.ensureMigratedLocked(p);
      if (doc === null) {
        return false;
      }
      if (SyncSpaceName.valid(rawName) === null) {
        throw new SyncFormatException('bad-space-name');
      }
      const deviceId = await this.getStr(p, 'device_id', '');
      const next = SpaceDocMerge.rename(doc, deviceId, rawName);
      if (next === null) {
        throw new SyncFormatException('not-owner');
      }
      await this.saveDoc(p, next);
      await p.put('space_name', next.name);
      await p.put('space_rev', next.revision);
      await this.setLastResult(p, '已改空间名为「' + next.name + '」', Date.now());
      await p.flush();
      return true;
    } finally {
      release();
    }
  }

  /** 本机改名（同步到别的设备）。 */
  async renameDevice(rawName: string): Promise<boolean> {
    const release = await acquireAppWrite(this.ctx);
    try {
      const p = await this.prefs();
      if (await this.loadSpace(p) === null) {
        throw new SyncFormatException('not-enabled');
      }
      const doc = await this.ensureMigratedLocked(p);
      if (doc === null) {
        return false;
      }
      const valid = SyncDeviceName.valid(rawName);
      if (valid === null) {
        throw new SyncFormatException('bad-device-name');
      }
      const deviceId = await this.getStr(p, 'device_id', '');
      const next = SpaceDocMerge.renameDevice(doc, deviceId, valid);
      if (next === null) {
        throw new SyncFormatException('bad-device-name');
      }
      await this.saveDoc(p, next);
      await p.put('device_name', valid);
      await p.flush();
      return true;
    } finally {
      release();
    }
  }

  /** 域主改任意设备（含成员）的显示名；只改显示名，不改设备号。 */
  async renameDeviceByOwner(targetDeviceId: string, rawName: string): Promise<boolean> {
    const release = await acquireAppWrite(this.ctx);
    try {
      const p = await this.prefs();
      if (await this.loadSpace(p) === null) {
        throw new SyncFormatException('not-enabled');
      }
      const doc = await this.ensureMigratedLocked(p);
      if (doc === null) {
        return false;
      }
      const actor = await this.getStr(p, 'device_id', '');
      if (actor !== doc.ownerDevice) {
        throw new SyncFormatException('not-owner');
      }
      const valid = SyncDeviceName.valid(rawName);
      if (valid === null) {
        throw new SyncFormatException('bad-device-name');
      }
      const next = SpaceDocMerge.renameDeviceByOwner(doc, actor, targetDeviceId, valid);
      if (next === null) {
        throw new SyncFormatException('bad-device');
      }
      await this.saveDoc(p, next);
      if (targetDeviceId === actor) {
        await p.put('device_name', valid);
      }
      await this.setLastResult(p, '已改设备显示名', Date.now());
      await p.flush();
      return true;
    } finally {
      release();
    }
  }

  /** 域主分配 / 升降角色（不能直接造第二个域主；转让走 transferOwner）。 */
  async assignRole(deviceId: string, role: string): Promise<boolean> {
    const release = await acquireAppWrite(this.ctx);
    try {
      const p = await this.prefs();
      if (await this.loadSpace(p) === null) {
        throw new SyncFormatException('not-enabled');
      }
      const doc = await this.ensureMigratedLocked(p);
      if (doc === null) {
        return false;
      }
      const actor = await this.getStr(p, 'device_id', '');
      // 权限调低时把已见该设备最大 seq 写进水位（B1-R）：水位内的历史版本/墓碑所有设备都接受。
      const versions = await this.loadVersions(p);
      let maxSeq = 0;
      for (let i = 0; i < versions.length; i++) {
        if (versions[i].deviceId === deviceId && versions[i].seq > maxSeq) {
          maxSeq = versions[i].seq;
        }
      }
      const next = SpaceDocMerge.assignRole(doc, actor, deviceId, role, maxSeq);
      if (next === null) {
        throw new SyncFormatException(role === ROLE_OWNER ? 'use-transfer' : 'not-owner');
      }
      await this.saveDoc(p, next);
      await p.flush();
      return true;
    } finally {
      release();
    }
  }

  /** 域主转让：新域主必须是已分配角色的设备；原域主变管理者。 */
  async transferOwner(newOwnerDevice: string): Promise<boolean> {
    const release = await acquireAppWrite(this.ctx);
    try {
      const p = await this.prefs();
      if (await this.loadSpace(p) === null) {
        throw new SyncFormatException('not-enabled');
      }
      const doc = await this.ensureMigratedLocked(p);
      if (doc === null) {
        return false;
      }
      const actor = await this.getStr(p, 'device_id', '');
      const next = SpaceDocMerge.transferOwner(doc, actor, newOwnerDevice);
      if (next === null) {
        throw new SyncFormatException('transfer-failed');
      }
      await this.saveDoc(p, next);
      await p.put('space_name', next.name);
      await p.put('owner_device', next.ownerDevice);
      await p.put('epoch', next.epoch);
      await p.put('space_rev', next.revision);
      await this.setLastResult(p, '已转让域主；原域主现在是管理者', Date.now());
      await p.flush();
      return true;
    } finally {
      release();
    }
  }

  /** 换锁公用：留下旧空间字段，改空间名/域主，然后重新生成钥匙+主题，epoch 用新文档的值。 */
  private async applyRotationLocked(p: preferences.Preferences, oldSpace: SyncSpace,
    nextDoc: SpaceDoc): Promise<SyncSpace> {
    const withMeta = new SyncSpace();
    withMeta.server = oldSpace.server;
    withMeta.spaceId = oldSpace.spaceId;
    withMeta.topic = oldSpace.topic;
    withMeta.keyBase64 = oldSpace.keyBase64;
    withMeta.scope = oldSpace.scope;
    withMeta.spaceName = nextDoc.name;
    withMeta.ownerDevice = nextDoc.ownerDevice;
    withMeta.epoch = Math.max(0, nextDoc.epoch - 1);
    const rotated = rotateSpace(withMeta);
    rotated.epoch = nextDoc.epoch;
    rotated.spaceName = nextDoc.name;
    rotated.ownerDevice = nextDoc.ownerDevice;
    rotated.revision = nextDoc.revision;
    await p.put('server', rotated.server);
    await p.put('space_id', rotated.spaceId);
    await p.put('topic', rotated.topic);
    await p.put('key_b64', rotated.keyBase64);
    await p.put('scope', rotated.scope);
    await p.put('space_name', rotated.spaceName === null ? '' : rotated.spaceName);
    await p.put('owner_device', rotated.ownerDevice);
    await p.put('epoch', rotated.epoch);
    await p.put('space_rev', rotated.revision);
    // 换锁后其余设备要用新配对码重新加入：清空旧的已见快照/摘要/游标，避免旧主题的游标挡住新内容。
    await p.put('published_digest', '');
    await p.put('seen_snapshots', '');
    await p.put('last_fetch_seconds', 0);
    await p.put('backfill_pending', true);
    await p.put('last_published_at', 0);
    const savedDoc = SpaceDocMerge.copyDoc(nextDoc, nextDoc.devices, nextDoc.events, nextDoc.leftDevices, '');
    await this.saveDoc(p, savedDoc);
    return rotated;
  }

  /**
   * 域主移出设备：真吊销 —— 立刻换新钥匙 + 新中转主题 + 新配对码（epoch+1）；设备名单移除它，
   * 它创建的事项标为创建者已离场；双方本机数据都不删。
   */
  async removeDevice(targetDeviceId: string): Promise<boolean> {
    const release = await acquireAppWrite(this.ctx);
    try {
      const p = await this.prefs();
      const space = await this.loadSpace(p);
      if (space === null) {
        throw new SyncFormatException('not-enabled');
      }
      const doc = await this.ensureMigratedLocked(p);
      if (doc === null) {
        return false;
      }
      const actor = await this.getStr(p, 'device_id', '');
      if (actor !== doc.ownerDevice) {
        throw new SyncFormatException('not-owner');
      }
      if (targetDeviceId === actor) {
        throw new SyncFormatException('must-transfer');
      }
      const remove = new Set<string>();
      remove.add(targetDeviceId);
      const versions = await this.loadVersions(p);
      const maxByDevice = new Map<string, number>();
      let seenMax = 0;
      for (let i = 0; i < versions.length; i++) {
        if (versions[i].deviceId === targetDeviceId && versions[i].seq > seenMax) {
          seenMax = versions[i].seq;
        }
      }
      maxByDevice.set(targetDeviceId, seenMax);
      const next = SpaceDocMerge.rotate(doc, actor, remove, maxByDevice);
      if (next === null) {
        throw new SyncFormatException('bad-device');
      }
      await this.applyRotationLocked(p, space, next);
      await this.setLastResult(p, '已移出设备并换锁：旧配对码已作废，请把新配对码当面给其余设备重新加入', Date.now());
      await p.flush();
      return true;
    } finally {
      release();
    }
  }

  /** 有设备主动退出后，域主确认换锁（移除已退出的设备，重新生成钥匙/主题/配对码）。 */
  async rotateForLeftDevices(): Promise<number> {
    const release = await acquireAppWrite(this.ctx);
    try {
      const p = await this.prefs();
      const space = await this.loadSpace(p);
      if (space === null) {
        throw new SyncFormatException('not-enabled');
      }
      const doc = await this.ensureMigratedLocked(p);
      if (doc === null) {
        return 0;
      }
      const actor = await this.getStr(p, 'device_id', '');
      if (actor !== doc.ownerDevice) {
        throw new SyncFormatException('not-owner');
      }
      if (doc.leftDevices.size === 0) {
        return 0;
      }
      const count = doc.leftDevices.size;
      const versions = await this.loadVersions(p);
      const maxByDevice = new Map<string, number>();
      doc.leftDevices.forEach((d: string) => {
        let seenMax = 0;
        for (let i = 0; i < versions.length; i++) {
          if (versions[i].deviceId === d && versions[i].seq > seenMax) {
            seenMax = versions[i].seq;
          }
        }
        maxByDevice.set(d, seenMax);
      });
      const next = SpaceDocMerge.rotateAll(doc, actor, doc.leftDevices, maxByDevice);
      if (next === null) {
        throw new SyncFormatException('not-owner');
      }
      await this.applyRotationLocked(p, space, next);
      await this.setLastResult(p, '已换锁：旧配对码作废，其余设备请用新配对码重新加入', Date.now());
      await p.flush();
      return count;
    } finally {
      release();
    }
  }

  /**
   * 用域主的新配对码重新加入（保留本机数据）：同一空间、更新的换锁代数才允许；只换钥匙/主题/
   * 空间名/域主/代数 + 重置联网游标，本机待办、版本、勾选设置全部保留。
   */
  async rejoinSpace(rawCode: string): Promise<void> {
    const release = await acquireAppWrite(this.ctx);
    try {
      const p = await this.prefs();
      const cur = await this.loadSpace(p);
      if (cur === null) {
        throw new SyncFormatException('not-enabled');
      }
      const doc = await this.ensureMigratedLocked(p);
      if (doc === null) {
        throw new SyncFormatException('not-enabled');
      }
      const decoded = decodePairCode(rawCode);
      if (decoded.spaceId !== cur.spaceId) {
        throw new SyncFormatException('not-same-space');
      }
      if (decoded.epoch <= doc.epoch) {
        throw new SyncFormatException('code-not-newer');
      }
      const deviceId = await this.getStr(p, 'device_id', '');
      const name = (decoded.spaceName !== null && SyncSpaceName.valid(decoded.spaceName) !== null) ?
        decoded.spaceName : doc.name;
      const owner = decoded.ownerDevice.length > 0 ? decoded.ownerDevice : doc.ownerDevice;
      // B7：重新配对后不再保留旧设备名单（被移出/旧角色会残留）；只留本机，收到域主新文档时再按权威表替换。
      const devices: SpaceDevice[] = [];
      const me = new SpaceDevice();
      me.deviceId = deviceId;
      me.name = await this.getStr(p, 'device_name', '我的设备');
      me.role = deviceId === owner ? ROLE_OWNER : ROLE_PENDING;
      me.viaLegacy = false;
      me.lastSyncAt = 0;
      me.allDaySync = true;
      devices.push(me);
      await p.put('server', decoded.server);
      await p.put('space_id', decoded.spaceId);
      await p.put('topic', decoded.topic);
      await p.put('key_b64', decoded.keyBase64);
      await p.put('scope', decoded.scope);
      await p.put('space_name', name);
      await p.put('owner_device', owner);
      await p.put('epoch', decoded.epoch);
      await p.put('space_rev', decoded.revision);
      doc.name = name;
      doc.ownerDevice = owner;
      doc.epoch = decoded.epoch;
      doc.legacyClaim = false;
      doc.devices = devices;
      doc.publisher = '';
      doc.revision = decoded.revision;
      await this.saveDoc(p, doc);
      // 新主题：旧游标/摘要不该挡住新内容。
      await p.put('published_digest', '');
      await p.put('seen_snapshots', '');
      await p.put('last_fetch_seconds', 0);
      await p.put('backfill_pending', true);
      await this.setLastResult(p, '已用新配对码重新加入「' + name + '」（本机数据保留，待域主确认角色）', Date.now());
      await p.flush();
    } finally {
      release();
    }
  }

  /**
   * 主动退出：先保存一条「我已退出」公告（下一次同步发给域主，域主看到后提示换锁），
   * 然后立刻在本机停用并保留全部本机数据。域主必须先转让域主（不能主动退出）。
   * 返回退出公告是否成功发出（没网时为 false，请让域主手动换锁）。
   */
  async exitSpace(): Promise<boolean> {
    let prepared = false;
    const release = await acquireAppWrite(this.ctx);
    try {
      const p = await this.prefs();
      if (await this.loadSpace(p) === null) {
        throw new SyncFormatException('not-enabled');
      }
      const doc = await this.ensureMigratedLocked(p);
      if (doc === null) {
        return false;
      }
      const actor = await this.getStr(p, 'device_id', '');
      if (doc.roleOf(actor) === ROLE_OWNER) {
        throw new SyncFormatException('owner-must-transfer');
      }
      doc.leftDevices.add(actor);
      doc.publisher = '';
      await this.saveDoc(p, doc);
      await p.flush();
      prepared = true;
    } finally {
      release();
    }
    let notified = false;
    if (prepared) {
      try {
        // 退出公告只发布、不拉取/应用对方快照：避免域主文档覆盖刚写的 leftDevices，
        // 也避免因本机在 leftDevices 中而把自己已收到的同步副本当隐藏项清掉。
        const r = await this.syncNow(false);
        notified = r.ok && r.sent > 0;
      } catch (e) {
        notified = false;
      }
    }
    await this.disable();
    return notified;
  }

  // ---------------- 每条事项的勾选 / 发给谁（编辑页） ----------------

  private async ledgerIdForEventLocked(eventId: string): Promise<number> {
    const ledger = await loadLedger(this.ctx);
    if (ledger === null) {
      throw new SyncLocalException('ledger-read-failed');
    }
    for (let i = 0; i < ledger.length; i++) {
      if (ledger[i].eventId === eventId) {
        return ledger[i].id;
      }
    }
    return -1;
  }

  /** 编辑页打开时读这条待办的同步设置（没有空间/待分配 → syncEnabled 或 canEdit 为 false）。 */
  async policyForEvent(eventId: string): Promise<EventPolicyInfo> {
    const release = await acquireAppWrite(this.ctx);
    try {
      const info = new EventPolicyInfo();
      const p = await this.prefs();
      const space = await this.loadSpace(p);
      if (space === null) {
        return info;
      }
      info.syncEnabled = true;
      const doc = await this.ensureMigratedLocked(p);
      const deviceId = await this.getStr(p, 'device_id', '');
      info.role = doc === null ? ROLE_PENDING : doc.roleOf(deviceId);
      if (doc === null) {
        return info;
      }
      const ledgerId = await this.ledgerIdForEventLocked(eventId);
      if (ledgerId < 0) {
        return info;
      }
      const links = await this.loadLinks(p);
      let todoId = '';
      for (let i = 0; i < links.length; i++) {
        if (links[i].ledgerId === ledgerId) {
          todoId = links[i].todoId;
          break;
        }
      }
      if (todoId.length === 0) {
        info.canEdit = info.role !== ROLE_PENDING;
        return info;
      }
      info.todoId = todoId;
      info.existsInSpace = true;
      const meta = doc.metaOf(todoId);
      info.canEdit = SyncVisibility.canEditEvent(doc, todoId, deviceId);
      if (meta === null) {
        info.creatorIsMe = true;
        return info;
      }
      info.enabled = meta.policy.enabled;
      if (meta.policy.targets !== null) {
        info.targets = Array.from(meta.policy.targets);
      }
      const creator = meta.creatorDevice.length > 0 ? meta.creatorDevice : doc.ownerDevice;
      info.creatorIsMe = creator === deviceId;
      return info;
    } finally {
      release();
    }
  }

  /**
   * 保存一条待办的同步策略（勾选 / 取消勾选 / 发给谁）。
   * 权限：域主/管理者可改任何；成员只能改自己创建的；待分配不能改。
   * 勾上但还没有同步版本时，下一次 captureLocal 会用本机当前内容补第一条版本。
   */
  async setPolicyForEvent(eventId: string, enabled: boolean, targets: string[] | null): Promise<void> {
    const release = await acquireAppWrite(this.ctx);
    try {
      const p = await this.prefs();
      if (await this.loadSpace(p) === null) {
        throw new SyncFormatException('not-enabled');
      }
      const doc = await this.ensureMigratedLocked(p);
      if (doc === null) {
        throw new SyncFormatException('not-enabled');
      }
      const deviceId = await this.getStr(p, 'device_id', '');
      const role = doc.roleOf(deviceId);
      if (role === ROLE_PENDING) {
        throw new SyncFormatException('pending-role');
      }
      const ledgerId = await this.ledgerIdForEventLocked(eventId);
      if (ledgerId < 0) {
        throw new SyncFormatException('ledger-read-failed');
      }
      const links = await this.loadLinks(p);
      let todoId = '';
      for (let i = 0; i < links.length; i++) {
        if (links[i].ledgerId === ledgerId) {
          todoId = links[i].todoId;
          break;
        }
      }
      if (todoId.length === 0) {
        todoId = newSyncId();
        const link = new SyncLink();
        link.todoId = todoId;
        link.ledgerId = ledgerId;
        links.push(link);
        await this.saveLinks(p, links);
      }
      const meta = doc.metaOf(todoId);
      const creator = (meta !== null && meta.creatorDevice.length > 0) ? meta.creatorDevice : deviceId;
      if (meta !== null && !SyncVisibility.canEditEvent(doc, todoId, deviceId)) {
        throw new SyncFormatException('no-permission');
      }
      const allowed = doc.assignedDevices();
      allowed.add(creator);
      allowed.add(deviceId);
      const policy = new EventSyncPolicy();
      if (enabled) {
        policy.enabled = true;
        if (targets === null) {
          policy.targets = null;
        } else {
          const cleaned = new Set<string>();
          for (let i = 0; i < targets.length; i++) {
            if (allowed.has(targets[i])) {
              cleaned.add(targets[i]);
            }
          }
          policy.targets = cleaned;
        }
      } else {
        policy.enabled = false;
        policy.targets = null;
      }
      const next = SpaceDocMerge.withEventPolicy(doc, todoId, creator, policy, deviceId);
      await this.saveDoc(p, next);
      await this.setLastResult(p, enabled ? '已勾选同步' : '已取消同步勾选（本机保留）', Date.now());
      await p.flush();
    } finally {
      release();
    }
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
    const doc = await this.ensureMigratedLocked(p);
    if (doc !== null && doc.roleOf(deviceId) === ROLE_PENDING) {
      // 待分配：不生成任何新版本（老版本原样留着，分配角色后再按规则过滤发出）。
      out.versions = versions;
      out.links = links;
      out.baseline = baseline;
      out.nextSeq = Math.floor(await this.getNum(p, 'next_seq', 0));
      return out;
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
      const meta = doc === null ? null : doc.metaOf(link.todoId);
      if (doc !== null && (meta === null || !meta.policy.enabled)) {
        // 未勾选 / 仅本机：不生成新版本；本机原件与已有基线保留。
        outLinks.push(link);
        if (baseRow !== undefined) {
          outBase.push(baseRow);
        }
        continue;
      }
      if (outcome.conflict) {
        // 冲突未决：不捕捉本机改动、不覆盖账本、不动 baseline
        outLinks.push(link);
        if (baseRow !== undefined) {
          outBase.push(baseRow);
        }
        continue;
      }
      if (baseRow === undefined) {
        // 刚勾选同步、还没有任何版本：用本机当前内容补第一条版本，别人才会收到。
        if (current !== null && validateContent(current).length === 0) {
          nextSeq++;
          sl.localVersion(link.todoId, current, deviceId, nextSeq);
          const row = new BaselineRow();
          row.todoId = link.todoId;
          row.content = contentToStored(current);
          outBase.push(row);
        } else if (current === null) {
          const row = new BaselineRow();
          row.todoId = link.todoId;
          row.content = null;
          outBase.push(row);
        }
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
    // 2) 账本里没有被链接的新行：新待办默认不勾（仅本机），不自动生成同步版本。
    //    只有在编辑页勾选后，setPolicyForEvent 才建链接+元数据，由上面的“刚勾选”分支补第一条版本。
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
          // 同步收到的副本总是删。manual 行：本机不是创建者 → 跟着创建者的删除一起删；
          // 本机是创建者 → 保留自己的原件（只有创建者自己能彻底删），对齐 Android shouldApplyRemoteTombstone。
          if (entry.source !== 'sync') {
            const docNow = await this.loadDoc(p);
            const localDeviceNow = await this.getStr(p, 'device_id', '');
            const creatorNow = docNow === null ? '' : docNow.creatorOf(o.todoId);
            const keepCreatorOriginal = creatorNow.length === 0 || creatorNow === localDeviceNow;
            if (keepCreatorOriginal) {
              continue;
            }
          }
      // 管理全部可访问日历（3.22.4）：本地事件/同步副本可能写在本应用任何一本可访问日历（目标日历）里。
      const r = await deleteTodoWithLedgerCore(this.ctx, entry.eventId, true);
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
        // 远端更新既有行时保留它原来的 source（manual 原件不能因为收到域主/管理者编辑就变成 sync 副本）。
        const r = await updateTodoWithLedgerCore(this.ctx, entry.eventId, itemFromContent(desired), '', entry.source, entry.id);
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
    const release = await acquireAppWrite(this.ctx);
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
    const doc = await this.ensureMigratedLocked(p);
    const deviceId = await this.getStr(p, 'device_id', '');
    const hidden: string[] = [];
    for (let i = 0; i < cap.versions.length; i++) {
      const id = cap.versions[i].todoId;
      if (!SyncVisibility.localVisible(doc, id, deviceId) && hidden.indexOf(id) < 0) {
        hidden.push(id);
      }
    }
    let pruneFailures = 0;
    if (hidden.length > 0) {
      pruneFailures = await this.pruneHidden(p, hidden, cap.links, cap.baseline);
    }
    const visible = SyncVisibility.filterLocalVersions(doc, cap.versions, deviceId);
    await this.saveVersions(p, visible);
    await this.saveLinks(p, cap.links);
    await this.saveBaseline(p, cap.baseline);
    await p.put('next_seq', cap.nextSeq);
    // B5：角色恢复（或被降级后重新分配）时，为本机创建者仍勾选、账本原件还在但版本被清掉的事项补回版本。
    if (doc !== null) {
      await this.repairMissingVersionsLocked(p, doc, deviceId, cap.links, cap.baseline);
    }
    const sl = new SyncLedger(visible);
    await this.recoverPending();
    const rep = await this.materialize(p, sl.outcomes(), cap.links, cap.baseline);
    if (pruneFailures > 0) {
      rep.calendarFailures += pruneFailures;
    }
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
    const release = await acquireAppWrite(this.ctx);
    try {
      const p = await this.prefs();
      const doc = await this.ensureMigratedLocked(p);
      const deviceId = await this.getStr(p, 'device_id', '');
      const versions = await this.loadVersions(p);
      const visible = SyncVisibility.filterLocalVersions(doc, versions, deviceId);
      return new SyncLedger(visible).conflicts();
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
    const release = await acquireAppWrite(this.ctx);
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
    const deviceIdForRole = await this.getStr(p, 'device_id', '');
    const gateDoc = await this.ensureMigratedLocked(p);
    // 冲突只由域主 / 管理者处理；成员不能选边（两份都留，等域主/管理者处理）。
    if (gateDoc !== null && !SyncAccessRules.canResolveConflict(gateDoc.roleOf(deviceIdForRole))) {
      throw new SyncFormatException('no-permission');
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
    const release = await acquireAppWrite(this.ctx);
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
    const doc = await this.ensureMigratedLocked(p);
    const deviceId = await this.getStr(p, 'device_id', '');
    const deviceName = await this.getStr(p, 'device_name', '');
    const out = this.buildOutgoing(doc, cap.versions, deviceId, deviceName, now);
    if (out.versions.length >= MAX_VERSIONS) {
      throw new SyncFormatException('too-many-versions');
    }
    const encrypted = await encryptPackage(out.bytes, space.keyBytes());
    await this.setLastResult(p, '已导出同步包：' + out.versions.length + ' 个版本，' + encrypted.length + ' 字节', now);
    await p.flush();
    const r = new ExportResult();
    r.bytes = encrypted;
    r.versionCount = out.versions.length;
    return r;
  }

  /** 只读预览：解密 → 解快照 → 合并计划 →（不落任何数据）。确认时重算并比对指纹。 */
  async inspectImport(packageBytes: Uint8Array): Promise<ImportInspection> {
    const release = await acquireAppWrite(this.ctx);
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
    const decoded = decodeSnapshotWithDoc(snapshot);
    const rawIncoming = decoded.versions;
    for (let i = 0; i < rawIncoming.length; i++) {
      if (rawIncoming[i].content.kind === KIND_CALENDAR) {
        throw new SyncFormatException('scope-mismatch');
      }
    }
    const cap = await this.captureLocal(p);
    await this.commitCapture(p, cap, Date.now());
    const deviceId = await this.getStr(p, 'device_id', '');
    const deviceName = await this.getStr(p, 'device_name', '');
    const ledger = await loadLedger(this.ctx);
    if (ledger === null) {
      throw new SyncLocalException('ledger-read-failed');
    }
    let localDoc = await this.ensureMigratedLocked(p);
    if (localDoc === null) {
      localDoc = new SpaceDoc();
      localDoc.name = SyncSpaceName.DEFAULT_OLD_SPACE;
      localDoc.ownerDevice = deviceId;
    }
    const prepared = SyncDocMergeEngine.prepare(localDoc, cap.versions, rawIncoming, decoded.doc,
      decoded.doc !== null ? decoded.doc.publisher : '', deviceId, deviceName, Date.now());
    const doc = prepared.doc;
    const localVersions = prepared.localVersions;
    const incoming = prepared.incomingVersions;
    const knownIds = new Set<string>();
    for (let i = 0; i < localVersions.length; i++) {
      knownIds.add(localVersions[i].todoId);
    }
    for (let i = 0; i < incoming.length; i++) {
      knownIds.add(incoming[i].todoId);
    }
    const active = new ActiveList();
    for (let i = 0; i < ledger.length; i++) {
      const e = ledger[i];
      // 用 ledgerId 找所属 todoId（link 里 ledgerId 对应）；只算文档允许本机看见的版本。
      let foundTodo = '';
      for (let j = 0; j < cap.links.length; j++) {
        if (cap.links[j].ledgerId === e.id) {
          foundTodo = cap.links[j].todoId;
          break;
        }
      }
      if (foundTodo.length === 0 || !knownIds.has(foundTodo)) {
        continue;
      }
      const entry = new ActiveEntry();
      entry.id = foundTodo;
      entry.content = contentFromLedger(e);
      active.items.push(entry);
    }
    const plan = planImport(localVersions, active.items, incoming, deviceId);
    const insp = new ImportInspection();
    insp.bytes = packageBytes;
    insp.plan = plan;
    insp.doc = doc;
    const hidden: string[] = [];
    for (let i = 0; i < cap.versions.length; i++) {
      const id = cap.versions[i].todoId;
      if (!SyncVisibility.localVisible(doc, id, deviceId) && hidden.indexOf(id) < 0) {
        hidden.push(id);
      }
    }
    insp.hiddenTodoIds = hidden;
    return insp;
  }

  /** 确认导入：重读本机 → 重算 → 指纹不同拒绝 preview-stale；相同才写版本/链接/账本。 */
  async applyImport(inspection: ImportInspection): Promise<ApplyReport> {
    const release = await acquireAppWrite(this.ctx);
    try {
      return await this.applyImportLocked(inspection);
    } finally {
      release();
    }
  }

  /** 预览/确认比较用：把 lastSyncAt 归零（prepare 每次会用新的 now 刷新它，但它不是受保护字段）。 */
  private compareDocText(doc: SpaceDoc | null): string {
    if (doc === null) {
      return '';
    }
    const devs: SpaceDevice[] = [];
    for (let i = 0; i < doc.devices.length; i++) {
      const d = doc.devices[i].clone();
      d.lastSyncAt = 0;
      devs.push(d);
    }
    const copy = SpaceDocMerge.copyDoc(doc, devs, doc.events, doc.leftDevices, doc.publisher);
    return SpaceDocCodec.encode(copy);
  }

  private async applyImportLocked(inspection: ImportInspection): Promise<ApplyReport> {
    const p = await this.prefs();
    const space = await this.loadSpace(p);
    if (space === null) {
      throw new SyncFormatException('not-enabled');
    }
    const fresh = await this.inspectImportLocked(inspection.bytes);
    // 比较预览/确认时忽略每台设备各记各的 lastSyncAt：prepare() 每次用新的 now 刷新它，不能因此判 preview-stale。
    const freshDocText = this.compareDocText(fresh.doc);
    const inspDocText = this.compareDocText(inspection.doc);
    if (fresh.plan.fingerprint !== inspection.plan.fingerprint || freshDocText !== inspDocText) {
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
    if (fresh.doc !== null) {
      await this.saveDoc(p, fresh.doc);
      // 域主在设备列表里给我改了显示名：采用它。
      for (let i = 0; i < fresh.doc.devices.length; i++) {
        if (fresh.doc.devices[i].deviceId === deviceId) {
          const ownerSetName = fresh.doc.devices[i].name.trim();
          if (ownerSetName.length > 0 && ownerSetName !== await this.getStr(p, 'device_name', '')) {
            await p.put('device_name', ownerSetName);
          }
          break;
        }
      }
    }
    await this.saveLinks(p, links);
    await p.put('next_seq', cap.nextSeq);
    if (fresh.doc !== null) {
      await this.repairMissingVersionsLocked(p, fresh.doc, deviceId, links, baseline);
    }
    await p.flush();
    const merged = new SyncLedger(plan.mergedVersions);
    await this.recoverPending();
    const rep = await this.materialize(p, plan.outcomes, links, baseline);
    // 被移出名单 / 取消勾选 / 待分配看不到的事项：非创建者本机的同步副本删掉（创建者本机保留）。
    if (fresh.hiddenTodoIds.length > 0) {
      const pruneFail = await this.pruneHidden(p, fresh.hiddenTodoIds, links, baseline);
      if (pruneFail > 0) {
        rep.calendarFailures += pruneFail;
      }
    }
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
   * 清理「文档不让本机看见」的同步副本：删本机日历/账本那条 + 链接 + 基线。
   * 只由 applyImport 在合并后的文档不再让本机可见时调用；创建者本机 localVisible 永远 true，不会被清。
   * 返回没删成功的条数（下一次恢复/同步会重试）。
   */
  private async pruneHidden(p: preferences.Preferences, hiddenIds: string[], links: SyncLink[],
    baseline: BaselineRow[]): Promise<number> {
    let failed = 0;
    const ledger = await loadLedger(this.ctx);
    if (ledger === null) {
      return hiddenIds.length;
    }
    for (let h = 0; h < hiddenIds.length; h++) {
      const todoId = hiddenIds[h];
      let linkIdx = -1;
      for (let i = 0; i < links.length; i++) {
        if (links[i].todoId === todoId) {
          linkIdx = i;
          break;
        }
      }
      if (linkIdx < 0) {
        for (let i = baseline.length - 1; i >= 0; i--) {
          if (baseline[i].todoId === todoId) {
            baseline.splice(i, 1);
          }
        }
        continue;
      }
      const ledgerId = links[linkIdx].ledgerId;
      let entry: LedgerEntry | null = null;
      for (let i = 0; i < ledger.length; i++) {
        if (ledger[i].id === ledgerId) {
          entry = ledger[i];
          break;
        }
      }
      if (entry === null) {
        links.splice(linkIdx, 1);
        for (let i = baseline.length - 1; i >= 0; i--) {
          if (baseline[i].todoId === todoId) {
            baseline.splice(i, 1);
          }
        }
        continue;
      }
      // B1：只删「收到的同步副本」（source=sync）；用户本机自己记的原件（manual）绝不动，
      // 链接与基线也保留 —— 待分配解除后还能凭账本原件补回版本（repairMissingVersionsLocked）。
      if (entry.source !== 'sync') {
        continue;
      }
      try {
        const r = await deleteTodoWithLedgerCore(this.ctx, entry.eventId, true);
        if (r.ok) {
          links.splice(linkIdx, 1);
          for (let i = baseline.length - 1; i >= 0; i--) {
            if (baseline[i].todoId === todoId) {
              baseline.splice(i, 1);
            }
          }
        } else {
          failed++;
        }
      } catch (e) {
        failed++;
      }
    }
    await this.saveLinks(p, links);
    await this.saveBaseline(p, baseline);
    await p.flush();
    return failed;
  }

  /**
   * B5 自动补写（对齐 Android repairMissingVersionsLocked）：某条已勾选、本机是创建者、账本原件还在，
   * 但版本表里一条版本都没有（待分配期间被清掉 / 上次写一半）→ 用当前本机内容补一条版本。
   * 待分配不补；不合法内容不补；失败下次 recover/导入再试。
   */
  private async repairMissingVersionsLocked(p: preferences.Preferences, doc: SpaceDoc, deviceId: string,
    links: SyncLink[], baseline: BaselineRow[]): Promise<void> {
    if (!isHexId(deviceId) || doc.roleOf(deviceId) === ROLE_PENDING) {
      return;
    }
    const versions = await this.loadVersions(p);
    const present = new Set<string>();
    for (let i = 0; i < versions.length; i++) {
      present.add(versions[i].todoId);
    }
    const ledger = await loadLedger(this.ctx);
    if (ledger === null) {
      return;
    }
    const ledgerById = new Map<number, LedgerEntry>();
    for (let i = 0; i < ledger.length; i++) {
      ledgerById.set(ledger[i].id, ledger[i]);
    }
    const linkByTodo = new Map<string, SyncLink>();
    for (let i = 0; i < links.length; i++) {
      linkByTodo.set(links[i].todoId, links[i]);
    }
    const baseByTodo = new Map<string, BaselineRow>();
    for (let i = 0; i < baseline.length; i++) {
      baseByTodo.set(baseline[i].todoId, baseline[i]);
    }
    const missing: string[] = [];
    doc.events.forEach((meta: EventMeta, todoId: string) => {
      if (!meta.policy.enabled || present.has(todoId)) {
        return;
      }
      const creator = meta.creatorDevice.length > 0 ? meta.creatorDevice : doc.ownerDevice;
      // 补版本也必须过角色门禁：creatorLeft 的旧创建者、被降级后无权改的事项不能补出别人会拒收的脏版本。
      if (creator === deviceId && SyncVisibility.canEditEvent(doc, todoId, deviceId)) {
        missing.push(todoId);
      }
    });
    if (missing.length === 0) {
      return;
    }
    const sl = new SyncLedger(versions);
    let nextSeq = Math.floor(await this.getNum(p, 'next_seq', 0));
    let changed = false;
    for (let i = 0; i < missing.length; i++) {
      const todoId = missing[i];
      const link = linkByTodo.get(todoId);
      if (link === undefined) {
        continue;
      }
      const entry = ledgerById.get(link.ledgerId);
      if (entry === undefined) {
        continue;
      }
      const current = contentFromLedger(entry);
      if (validateContent(current).length > 0) {
        continue;
      }
      nextSeq++;
      sl.localVersion(todoId, current, deviceId, nextSeq);
      const baseRow = baseByTodo.get(todoId);
      if (baseRow !== undefined) {
        baseRow.content = contentToStored(current);
      } else {
        const row = new BaselineRow();
        row.todoId = todoId;
        row.content = contentToStored(current);
        baseline.push(row);
      }
      changed = true;
    }
    if (changed) {
      await this.saveVersions(p, sl.all());
      await p.put('next_seq', nextSeq);
      await this.saveBaseline(p, baseline);
    }
  }

  /**
   * 一次联网同步（对齐 Android SyncEngine.syncNow 的主流程）：
   * 捕捉本机改动 → GET 专用主题缓存 → 组包 → 逐个新快照 inspect/apply → 需要时发布整包 → 落游标/摘要。
   * 任何失败如实返回 error 机器码，不写成功摘要。
   */
  async syncNow(pullIncoming: boolean = true): Promise<NetSyncResult> {
    const release = await acquireAppWrite(this.ctx);
    try {
      return await this.syncNowLocked(pullIncoming);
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
  private async syncNowLocked(pullIncoming: boolean = true): Promise<NetSyncResult> {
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
    if (pullIncoming) {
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
        const curDoc = await this.ensureMigratedLocked(p);
        const curDev = await this.getStr(p, 'device_id', '');
        const curName = await this.getStr(p, 'device_name', '');
        const curOut = this.buildOutgoing(curDoc, cur, curDev, curName, Date.now(), false);
        // 不能拿快照里全部原始版本算：接收方按自己的可见名单/角色/待分配过滤过，要用过滤后的 incomingVersions。
        const snapDigest = this.normalizedDigest(insp.plan.incomingVersions, curDoc);
        tracker.onIncomingApplied(snapDigest, curOut.digest);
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
    let outgoing: OutgoingBundle | null = null;
    if (error.length === 0) {
      try {
        localVersions = await this.loadVersions(p);
        const docNow = await this.ensureMigratedLocked(p);
        const devNow = await this.getStr(p, 'device_id', '');
        const nameNow = await this.getStr(p, 'device_name', '');
        // 摘要用不刷新 lastSyncAt 的稳定文档；真正发布用 touch=true 的文档（仅发布字节不同，摘要保持一致）。
        const stableOut = this.buildOutgoing(docNow, localVersions, devNow, nameNow, Date.now(), false);
        localDigest = stableOut.digest;
        outgoing = this.buildOutgoing(docNow, localVersions, devNow, nameNow, Date.now(), true);
      } catch (e) {
        error = e instanceof SyncLocalException ? (e as SyncLocalException).code : 'internal-error';
        advance = false;
      }
    }
    if (error.length === 0 && outgoing !== null && tracker.shouldPublish(localDigest, Date.now())) {
      try {
        const encrypted = await encryptPackage(outgoing.bytes, space.keyBytes());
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

export const SYNC_OFF_SUMMARY = '未开启（默认关闭）。开启后只同步你在编辑页勾选「同步到其他设备」的事项：每条可选全部设备 / 指定设备 / 仅本机；新建待办默认不同步。不同步设置、AI Key、ntfy 收件设置和日志。';

export async function syncSummaryText(ctx: common.UIAbilityContext): Promise<string> {
  try {
    const p = await preferences.getPreferences(ctx, { name: PREFS });
    const enabled = await p.get('enabled', false);
    if (enabled !== true) {
      return SYNC_OFF_SUMMARY;
    }
    const st = await new SyncEngine(ctx).status();
    let lines = '已开启 · ' + (st.spaceName.length > 0 ? '空间「' + st.spaceName + '」' : '同步空间');
    lines += ' · 我的角色：' + roleLabel(st.role) + ' · ' + st.devices.length + ' 台设备';
    lines += ' · 联网同步（端到端加密，经 ntfy 专用主题中转）';
    if (st.role === ROLE_PENDING) {
      lines += '\n已加入，等域主分配角色';
    } else {
      lines += '\n逐条勾选同步：编辑页勾上「同步到其他设备」才发；未勾的只在本机';
    }
    if (st.conflictCount > 0) {
      lines += '\n冲突待处理 ' + st.conflictCount + ' 条，点开去选';
    }
    if (st.skippedBootstrap > 0) {
      lines += '\n有 ' + st.skippedBootstrap + ' 条旧待办数据不合法，没纳入同步（点开看处理办法）';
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
  if (code === 'bad-space-name') {
    return '空间名要填 1～20 个字（不能全是空白）';
  }
  if (code === 'bad-device-name') {
    return '设备名要填 1～24 个字（不能全是空白）';
  }
  if (code === 'not-owner') {
    return '只有域主能做这个操作';
  }
  if (code === 'pending-role') {
    return '你已加入，等域主分配角色后才能同步和修改';
  }
  if (code === 'no-permission') {
    return '只有创建者或域主 / 管理者能改这条事项的同步设置';
  }
  if (code === 'owner-must-transfer') {
    return '域主不能直接退出：请先把域主转让给另一台已分配角色的设备，或直接停用同步';
  }
  if (code === 'use-transfer') {
    return '域主只能通过「转让域主」给别人，不能直接再设一个域主';
  }
  if (code === 'transfer-failed') {
    return '转让失败：对方必须是已分配角色的在线设备';
  }
  if (code === 'code-not-newer') {
    return '这个配对码不是换锁后的新码（代数不够新），旧码已经作废';
  }
  if (code === 'not-same-space') {
    return '这不是当前空间的配对码（空间号不同）；要换空间请先停用同步';
  }
  if (code === 'must-transfer') {
    return '不能移出自己：域主请改用「转让域主」或直接停用同步';
  }
  if (code === 'bad-device') {
    return '目标设备不在当前空间名单里';
  }
  if (code === 'bad-space-doc') {
    return '同步包里的空间文档（空间名/设备/名单）不合法，已拒绝（没有改动本机数据）';
  }
  if (code === 'space-doc-read-failed') {
    return '本机空间文档坏了；本轮没有改任何数据，可在同步页处理或停用后重新加入';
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
