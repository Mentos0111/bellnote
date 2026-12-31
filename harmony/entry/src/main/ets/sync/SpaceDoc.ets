/**
 * 同步空间的「空间文档」：空间名 + 设备名单/角色 + 每条事项的同步设置（创建者 / 是否同步 / 发给谁）。
 * ArkTS 移植自 Android 3.22.1 SyncAccessRules.kt + SyncSpaceDoc.kt（同一 wire 格式，BNDOC1）。
 *
 * 纯规则：不碰数据库/网络/界面。随加密快照 v3 一起走，只有随机 todoId，不含待办正文。
 * 安全边界：按正常安装的 App 内规则执行，防误操作和普通成员乱改，不防故意改客户端作弊。
 */
import { SyncVersion, isHexId, KIND_BELLNOTE } from './SyncModels';

export const ROLE_OWNER = 'owner';
export const ROLE_ADMIN = 'admin';
export const ROLE_MEMBER = 'member';
export const ROLE_PENDING = 'pending';

export function roleLabel(role: string): string {
  if (role === ROLE_OWNER) {
    return '域主';
  }
  if (role === ROLE_ADMIN) {
    return '管理者';
  }
  if (role === ROLE_MEMBER) {
    return '成员';
  }
  return '待分配';
}

export function roleFromWire(raw: string): string {
  if (raw === ROLE_OWNER || raw === ROLE_ADMIN || raw === ROLE_MEMBER || raw === ROLE_PENDING) {
    return raw;
  }
  return ROLE_PENDING;
}

/** 空间名规则：1～20 字，仅域主可改；可重名，重名列表自动加短编号。 */
export class SyncSpaceName {
  static readonly MAX_LENGTH: number = 20;
  static readonly DEFAULT_OLD_SPACE: string = '我的空间';
  static readonly UNNAMED_LEGACY_JOIN: string = '未命名空间';

  static valid(raw: string): string | null {
    const name = raw.trim();
    if (name.length === 0 || name.length > 20) {
      return null;
    }
    for (let i = 0; i < name.length; i++) {
      const code = name.charCodeAt(i);
      if (code < 0x20 || code === 0x7f) {
        return null;
      }
    }
    return name;
  }
}

/** 设备名：去首尾空白后 1～24 字，不含控制字符。 */
export class SyncDeviceName {
  static readonly MAX_LENGTH: number = 24;

  static valid(raw: string): string | null {
    const name = raw.trim();
    if (name.length === 0 || name.length > 24) {
      return null;
    }
    for (let i = 0; i < name.length; i++) {
      const code = name.charCodeAt(i);
      if (code < 0x20 || code === 0x7f) {
        return null;
      }
    }
    return name;
  }
}

/** 一条事项的同步设置。enabled=false 仅本机；targets=null 全部设备。 */
export class EventSyncPolicy {
  enabled: boolean = false;
  targets: Set<string> | null = null;

  clone(): EventSyncPolicy {
    const p = new EventSyncPolicy();
    p.enabled = this.enabled;
    p.targets = this.targets === null ? null : new Set<string>(this.targets);
    return p;
  }
}

export function localOnlyPolicy(): EventSyncPolicy {
  return new EventSyncPolicy();
}

export function allDevicesPolicy(): EventSyncPolicy {
  const p = new EventSyncPolicy();
  p.enabled = true;
  p.targets = null;
  return p;
}

export class SpaceDevice {
  deviceId: string = '';
  name: string = '';
  role: string = ROLE_PENDING;
  viaLegacy: boolean = false;
  lastSyncAt: number = 0;
  /** 显示名自己的来源版本（对齐 Android）：域主改名写新 revision，成员自改名沿用当前 revision。 */
  nameRev: number = 0;
  /**
   * 本设备是否支持「bellnote + allDay」传递（3.22.4 起的新能力）。
   * 发布空间文档时自报；解码缺第 7 列按 false = 旧版。任何旧版在场时新版暂缓发送全天 bellnote 版本。
   */
  allDaySync: boolean = false;

  clone(): SpaceDevice {
    const d = new SpaceDevice();
    d.deviceId = this.deviceId;
    d.name = this.name;
    d.role = this.role;
    d.viaLegacy = this.viaLegacy;
    d.lastSyncAt = this.lastSyncAt;
    d.nameRev = this.nameRev;
    d.allDaySync = this.allDaySync;
    return d;
  }
}

export class EventMeta {
  todoId: string = '';
  creatorDevice: string = '';
  policy: EventSyncPolicy = new EventSyncPolicy();
  creatorLeft: boolean = false;
  rev: number = 0;
  updatedBy: string = '';
}

/** 空间文档。所有字段可合并；events 只按随机 todoId 索引，不含标题/时间/备注。 */
export class SpaceDoc {
  name: string = '';
  ownerDevice: string = '';
  epoch: number = 0;
  legacyClaim: boolean = false;
  devices: SpaceDevice[] = [];
  events: Map<string, EventMeta> = new Map<string, EventMeta>();
  leftDevices: Set<string> = new Set<string>();
  publisher: string = '';
  /** 受保护字段（空间名/域主/角色表/退出名单/legacyClaim/水位）的单调版本号（对齐 Android）。 */
  revision: number = 0;
  /** 角色降级水位（B1-R）：seq ≤ 水位的历史版本（含删除墓碑）所有设备都接受，seq > 水位按当前角色判。 */
  roleSeqCaps: Map<string, number> = new Map<string, number>();
  /** B1-R8：迁移期曾从稳定文档得知的域主；等它本人文档到达前不让 bothLegacy 的 min-id 覆盖。 */
  stableOwner: string = '';
  /** B1-R9：产生 stableOwner 的稳定文档 revision（更高 revision 的稳定文档可更新提示）。 */
  stableOwnerRev: number = 0;

  device(deviceId: string): SpaceDevice | null {
    for (let i = 0; i < this.devices.length; i++) {
      if (this.devices[i].deviceId === deviceId) {
        return this.devices[i];
      }
    }
    return null;
  }

  roleOf(deviceId: string): string {
    if (deviceId.length > 0 && deviceId === this.ownerDevice) {
      return ROLE_OWNER;
    }
    const d = this.device(deviceId);
    return d === null ? ROLE_PENDING : d.role;
  }

  isOwner(deviceId: string): boolean {
    return deviceId.length > 0 && deviceId === this.ownerDevice;
  }

  /** 「全部设备」：已分配角色（非待分配、未退出）的设备，含域主。 */
  assignedDevices(): Set<string> {
    const out = new Set<string>();
    for (let i = 0; i < this.devices.length; i++) {
      const d = this.devices[i];
      if (d.role !== ROLE_PENDING && !this.leftDevices.has(d.deviceId)) {
        out.add(d.deviceId);
      }
    }
    if (this.ownerDevice.length > 0 && !this.leftDevices.has(this.ownerDevice)) {
      out.add(this.ownerDevice);
    }
    return out;
  }

  metaOf(todoId: string): EventMeta | null {
    const m = this.events.get(todoId);
    return m === undefined ? null : m;
  }

  /** 当前空间里参与同步的设备是否全都支持 bellnote+allDay；设备表为空按 false 保守处理。 */
  allDevicesSupportBellnoteAllDay(): boolean {
    if (this.devices.length === 0) {
      return false;
    }
    for (let i = 0; i < this.devices.length; i++) {
      const d = this.devices[i];
      if (!this.leftDevices.has(d.deviceId) && !d.allDaySync) {
        return false;
      }
    }
    if (this.ownerDevice.length > 0 && this.device(this.ownerDevice) === null &&
      !this.leftDevices.has(this.ownerDevice)) {
      return false;
    }
    return true;
  }

  /** 事项的生效创建者：元数据为空（老数据未定）时归域主。 */
  creatorOf(todoId: string): string {
    const m = this.events.get(todoId);
    if (m !== undefined && m.creatorDevice.length > 0) {
      return m.creatorDevice;
    }
    return this.ownerDevice;
  }

  /** 受保护字段是否等价（忽略 lastSyncAt 这种每台设备各记各的、非受保护数据）。 */
  protectedEquivalent(other: SpaceDoc): boolean {
    if (this.name !== other.name || this.ownerDevice !== other.ownerDevice ||
      this.legacyClaim !== other.legacyClaim) {
      return false;
    }
    if (this.leftDevices.size !== other.leftDevices.size) {
      return false;
    }
    let leftSame = true;
    this.leftDevices.forEach((id: string) => {
      if (!other.leftDevices.has(id)) {
        leftSame = false;
      }
    });
    if (!leftSame || this.roleSeqCaps.size !== other.roleSeqCaps.size ||
      this.stableOwner !== other.stableOwner || this.stableOwnerRev !== other.stableOwnerRev) {
      return false;
    }
    let capsSame = true;
    this.roleSeqCaps.forEach((c: number, id: string) => {
      const o = other.roleSeqCaps.get(id);
      if (o === undefined || o !== c) {
        capsSame = false;
      }
    });
    if (!capsSame || this.devices.length !== other.devices.length) {
      return false;
    }
    const a: string[] = [];
    for (let i = 0; i < this.devices.length; i++) {
      const d = this.devices[i];
      a.push(d.deviceId + '|' + d.name + '|' + d.role + '|' + (d.viaLegacy ? '1' : '0') + '|' +
        Math.floor(d.nameRev).toString());
    }
    const b: string[] = [];
    for (let i = 0; i < other.devices.length; i++) {
      const d = other.devices[i];
      b.push(d.deviceId + '|' + d.name + '|' + d.role + '|' + (d.viaLegacy ? '1' : '0') + '|' +
        Math.floor(d.nameRev).toString());
    }
    a.sort();
    b.sort();
    for (let i = 0; i < a.length; i++) {
      if (a[i] !== b[i]) {
        return false;
      }
    }
    return true;
  }

  touchLocal(localDevice: string, localName: string, now: number): SpaceDoc {
    if (localDevice.length === 0) {
      return this;
    }
    const list: SpaceDevice[] = [];
    for (let i = 0; i < this.devices.length; i++) {
      list.push(this.devices[i].clone());
    }
    let idx = -1;
    for (let i = 0; i < list.length; i++) {
      if (list[i].deviceId === localDevice) {
        idx = i;
        break;
      }
    }
    if (idx >= 0) {
      const d = list[idx];
      list[idx] = d.clone();
      list[idx].name = localName.trim().length > 0 ? localName : d.name;
      list[idx].lastSyncAt = Math.max(d.lastSyncAt, now);
      list[idx].allDaySync = true;
    } else {
      const d = new SpaceDevice();
      d.deviceId = localDevice;
      d.name = localName;
      d.role = localDevice === this.ownerDevice ? ROLE_OWNER : ROLE_PENDING;
      d.viaLegacy = false;
      d.lastSyncAt = now;
      d.allDaySync = true;
      list.push(d);
    }
    return SpaceDocMerge.copyDoc(this, list, this.events, this.leftDevices, '');
  }
}

/** 空间文档的文本编码（BNDOC1，与 Android SpaceDocCodec 逐字节一致）。 */
export class SpaceDocCodec {
  static readonly HEADER: string = 'BNDOC1';

  private static enc(s: string): string {
    try {
      return encodeURIComponent(s);
    } catch (e) {
      return '';
    }
  }

  private static dec(s: string): string {
    try {
      return decodeURIComponent(s.split('+').join(' '));
    } catch (e) {
      return '';
    }
  }

  static encode(doc: SpaceDoc): string {
    let sb = 'BNDOC1\n';
    sb += 'name=' + SpaceDocCodec.enc(doc.name) + '\n';
    sb += 'owner=' + doc.ownerDevice + '\n';
    sb += 'epoch=' + Math.floor(doc.epoch).toString() + '\n';
    sb += 'claim=' + (doc.legacyClaim ? '1' : '0') + '\n';
    sb += 'rev=' + Math.floor(doc.revision).toString() + '\n';
    sb += 'pub=' + doc.publisher + '\n';
    const devs = doc.devices.slice();
    devs.sort((a: SpaceDevice, b: SpaceDevice) => a.deviceId < b.deviceId ? -1 : (a.deviceId > b.deviceId ? 1 : 0));
    for (let i = 0; i < devs.length; i++) {
      const d = devs[i];
      sb += 'dev=' + d.deviceId + '\t' + d.role + '\t' + (d.viaLegacy ? '1' : '0') + '\t' +
        Math.floor(d.lastSyncAt).toString() + '\t' + SpaceDocCodec.enc(d.name) + '\t' +
        Math.floor(d.nameRev).toString() + '\t' + (d.allDaySync ? '1' : '0') + '\n';
    }
    const left = Array.from(doc.leftDevices);
    left.sort();
    for (let i = 0; i < left.length; i++) {
      sb += 'left=' + left[i] + '\n';
    }
    const capIds = Array.from(doc.roleSeqCaps.keys());
    capIds.sort();
    for (let i = 0; i < capIds.length; i++) {
      const cap = doc.roleSeqCaps.get(capIds[i]) as number;
      sb += 'cap=' + capIds[i] + '\t' + Math.floor(cap).toString() + '\n';
    }
    sb += 'stable=' + doc.stableOwner + '\n';
    sb += 'srev=' + Math.floor(doc.stableOwnerRev).toString() + '\n';
    const ids = Array.from(doc.events.keys());
    ids.sort();
    for (let i = 0; i < ids.length; i++) {
      const m = doc.events.get(ids[i]) as EventMeta;
      let targets = 'A';
      if (m.policy.targets !== null) {
        const ts = Array.from(m.policy.targets);
        ts.sort();
        targets = 'S' + ts.join(',');
      }
      sb += 'ev=' + ids[i] + '\t' + m.creatorDevice + '\t' + (m.policy.enabled ? '1' : '0') + '\t' +
        (m.creatorLeft ? '1' : '0') + '\t' + Math.floor(m.rev).toString() + '\t' + m.updatedBy + '\t' + targets + '\n';
    }
    return sb;
  }

  /** 坏文档 / 缺头 → null（调用方当作没有随包文档，旧兼容）。未知行忽略。 */
  static decode(raw: string | null): SpaceDoc | null {
    if (raw === null) {
      return null;
    }
    const lines = raw.split('\n');
    if (lines.length === 0 || lines[0] !== SpaceDocCodec.HEADER) {
      return null;
    }
    const doc = new SpaceDoc();
    try {
      for (let i = 1; i < lines.length; i++) {
        const line = lines[i];
        if (line.length === 0) {
          continue;
        }
        const eq = line.indexOf('=');
        if (eq <= 0) {
          continue;
        }
        const key = line.substring(0, eq);
        const value = line.substring(eq + 1);
        if (key === 'name') {
          doc.name = SpaceDocCodec.dec(value);
        } else if (key === 'owner') {
          doc.ownerDevice = isHexId(value) ? value : '';
        } else if (key === 'epoch') {
          const n = parseInt(value, 10);
          doc.epoch = isNaN(n) ? 0 : n;
        } else if (key === 'claim') {
          doc.legacyClaim = value === '1';
        } else if (key === 'rev') {
          const rv = parseInt(value, 10);
          doc.revision = isNaN(rv) || rv < 0 ? 0 : rv;
        } else if (key === 'pub') {
          doc.publisher = isHexId(value) ? value : '';
        } else if (key === 'left') {
          if (isHexId(value)) {
            doc.leftDevices.add(value);
          }
        } else if (key === 'cap') {
          const p = value.split('\t');
          const cap = parseInt(p[1], 10);
          if (p.length >= 2 && isHexId(p[0]) && !isNaN(cap) && cap >= 0) {
            doc.roleSeqCaps.set(p[0], cap);
          }
        } else if (key === 'stable') {
          doc.stableOwner = isHexId(value) ? value : '';
        } else if (key === 'srev') {
          const sv = parseInt(value, 10);
          doc.stableOwnerRev = isNaN(sv) || sv < 0 ? 0 : sv;
        } else if (key === 'dev') {
          const p = value.split('\t');
          if (p.length >= 5 && isHexId(p[0])) {
            const d = new SpaceDevice();
            d.deviceId = p[0];
            d.name = SpaceDocCodec.dec(p[4]);
            d.role = roleFromWire(p[1]);
            d.viaLegacy = p[2] === '1';
            const t = parseInt(p[3], 10);
            d.lastSyncAt = isNaN(t) ? 0 : t;
            const nr = p.length >= 6 ? parseInt(p[5], 10) : NaN;
            // 缺列/坏值按文档 revision 兜底，保守保护域主已设的新名不被旧快照盖回。
            d.nameRev = p.length >= 6 && !isNaN(nr) && nr >= 0 ? nr : doc.revision;
            // 第 7 列 = 全天同步能力；旧文档没有这列 → false（旧版）。
            d.allDaySync = p.length >= 7 && p[6] === '1';
            doc.devices.push(d);
          }
        } else if (key === 'ev') {
          const p = value.split('\t');
          if (p.length >= 7 && isHexId(p[0])) {
            let targets: Set<string> | null = null;
            if (p[6] === 'A') {
              targets = null;
            } else if (p[6].startsWith('S')) {
              targets = new Set<string>();
              const parts = p[6].substring(1).split(',');
              for (let j = 0; j < parts.length; j++) {
                if (parts[j].length > 0) {
                  targets.add(parts[j]);
                }
              }
            } else {
              targets = null;
            }
            const m = new EventMeta();
            m.todoId = p[0];
            m.creatorDevice = isHexId(p[1]) ? p[1] : '';
            m.policy.enabled = p[2] === '1';
            m.policy.targets = targets;
            m.creatorLeft = p[3] === '1';
            const rv = parseInt(p[4], 10);
            m.rev = isNaN(rv) ? 0 : rv;
            m.updatedBy = p[5];
            doc.events.set(p[0], m);
          }
        }
      }
    } catch (e) {
      return null;
    }
    if (doc.epoch < 0) {
      doc.epoch = 0;
    }
    return doc;
  }
}

/** 角色与权限「纯规则层」（对齐 Android SyncAccessRules.kt）。 */
export class SyncAccessRules {
  static canViewSpaceContent(role: string): boolean {
    return role !== ROLE_PENDING;
  }

  static canCreateEvent(role: string): boolean {
    return role !== ROLE_PENDING;
  }

  static canEditEvent(role: string, actorDevice: string, creatorDevice: string, creatorLeft: boolean): boolean {
    if (role === ROLE_OWNER || role === ROLE_ADMIN) {
      return true;
    }
    if (role === ROLE_MEMBER) {
      return !creatorLeft && actorDevice === creatorDevice;
    }
    return false;
  }

  static canDeleteEventEverywhere(role: string, actorDevice: string, creatorDevice: string,
    creatorLeft: boolean): boolean {
    if (role === ROLE_PENDING) {
      return false;
    }
    if (creatorLeft) {
      return role === ROLE_OWNER || role === ROLE_ADMIN;
    }
    return actorDevice === creatorDevice;
  }

  static canResolveConflict(role: string): boolean {
    return role === ROLE_OWNER || role === ROLE_ADMIN;
  }

  static canManageDevices(role: string): boolean {
    return role === ROLE_OWNER;
  }

  static canInvite(role: string): boolean {
    return role !== ROLE_PENDING;
  }

  static canRenameSpace(role: string): boolean {
    return role === ROLE_OWNER;
  }

  static canExit(role: string, ownerIsLastDevice: boolean): boolean {
    return role !== ROLE_OWNER;
  }

  static roleAfterTransfer(role: string): string {
    return role === ROLE_OWNER ? ROLE_ADMIN : role;
  }

  static recipients(policy: EventSyncPolicy, allAssignedDevices: Set<string>, creatorDevice: string): Set<string> {
    const out = new Set<string>();
    if (!policy.enabled) {
      return out;
    }
    const base = policy.targets === null ? allAssignedDevices : policy.targets;
    base.forEach((id: string) => {
      out.add(id);
    });
    if (creatorDevice.length > 0) {
      out.add(creatorDevice);
    }
    return out;
  }

  static removedRecipients(before: EventSyncPolicy, after: EventSyncPolicy, allAssignedDevices: Set<string>,
    creatorDevice: string): Set<string> {
    const was = SyncAccessRules.recipients(before, allAssignedDevices, creatorDevice);
    const now = SyncAccessRules.recipients(after, allAssignedDevices, creatorDevice);
    const out = new Set<string>();
    was.forEach((id: string) => {
      if (!now.has(id) && id !== creatorDevice) {
        out.add(id);
      }
    });
    return out;
  }
}

/** 空间文档合并（纯函数，顺序无关收敛）。 */
export class SpaceDocMerge {
  static copyDoc(base: SpaceDoc, devices: SpaceDevice[], events: Map<string, EventMeta>,
    left: Set<string>, publisher: string): SpaceDoc {
    const d = new SpaceDoc();
    d.name = base.name;
    d.ownerDevice = base.ownerDevice;
    d.epoch = base.epoch;
    d.legacyClaim = base.legacyClaim;
    d.devices = devices;
    d.events = events;
    d.leftDevices = left;
    d.publisher = publisher;
    d.revision = base.revision;
    d.roleSeqCaps = new Map<string, number>(base.roleSeqCaps);
    d.stableOwner = base.stableOwner;
    d.stableOwnerRev = base.stableOwnerRev;
    return d;
  }

  static cloneMeta(m: EventMeta): EventMeta {
    const nm = new EventMeta();
    nm.todoId = m.todoId;
    nm.creatorDevice = m.creatorDevice;
    nm.policy = m.policy.clone();
    nm.creatorLeft = m.creatorLeft;
    nm.rev = m.rev;
    nm.updatedBy = m.updatedBy;
    return nm;
  }

  static legacySeed(localDevice: string, localName: string, now: number): SpaceDoc {
    const doc = new SpaceDoc();
    doc.name = SyncSpaceName.DEFAULT_OLD_SPACE;
    doc.ownerDevice = localDevice;
    doc.epoch = 0;
    doc.legacyClaim = true;
    if (localDevice.length > 0) {
      const d = new SpaceDevice();
      d.deviceId = localDevice;
      d.name = localName;
      d.role = ROLE_OWNER;
      d.viaLegacy = true;
      d.lastSyncAt = now;
      d.allDaySync = true;
      doc.devices.push(d);
    }
    return doc;
  }

  static merge(local: SpaceDoc, incoming: SpaceDoc | null, sender: string, localDevice: string,
    localName: string, now: number): SpaceDoc {
    if (incoming === null) {
      const touched = local.touchLocal(localDevice, localName, now);
      touched.publisher = '';
      return touched;
    }
    const snd = (incoming.publisher.length > 0 && isHexId(incoming.publisher)) ? incoming.publisher : sender;
    const prevOwner = local.ownerDevice;
    const incOwner = isHexId(incoming.ownerDevice) ? incoming.ownerDevice : '';
    const bothLegacy = local.legacyClaim && incoming.legacyClaim;
    const mineDevice = local.device(localDevice);
    const localViaLegacy = mineDevice !== null && mineDevice.viaLegacy;

    // B1-R9：stableOwner 保留本机已记录提示（不按 min 合并冲突来源）；更高 revision 的稳定文档可更新提示。
    let stableOwnerSeen = local.stableOwner;
    let stableOwnerRevSeen = local.stableOwnerRev;
    if (incoming.stableOwner.length > 0 &&
      (stableOwnerSeen.length === 0 || incoming.stableOwnerRev > stableOwnerRevSeen)) {
      stableOwnerSeen = incoming.stableOwner;
      stableOwnerRevSeen = incoming.stableOwnerRev;
    }
    if (local.legacyClaim && !incoming.legacyClaim && incOwner.length > 0 &&
      (stableOwnerSeen.length === 0 || incoming.revision > stableOwnerRevSeen)) {
      stableOwnerSeen = incOwner;
      stableOwnerRevSeen = incoming.revision;
    }
    const stableOwnerKnown = stableOwnerSeen.length > 0;

    let owner = prevOwner;
    // B1-R：只有发送者就是 incoming 文档写明的域主时才采纳稳定文档；
    // 待分配新设备转发的稳定文档不能用空设备表/空水位清掉老空间的 viaLegacy 标记。
    // B1-R9-2：已记录稳定域主本人（snd===local.stableOwner）发布的同名确认或转让公告都认；
    // 文档 owner 自己发布时：无记录沿用 revision 前置，与记录一致则认，或 revision 更高可更新提示。
    const migrationAdopt = local.legacyClaim && !incoming.legacyClaim && incOwner.length > 0 && (
      (local.stableOwner.length > 0 && snd === local.stableOwner) ||
      (snd === incOwner && (
        (local.stableOwner.length === 0 && incoming.revision >= local.revision) ||
        incOwner === local.stableOwner ||
        incoming.revision > local.stableOwnerRev
      ))
    );
    // 晚升级老设备先收到「非域主转发的稳定文档」（owner 字段仍写真域主）：
    // 只在它确认本地自称域主没变时清 claim；若写的是别人，保留 claim 等真域主文档到达。
    const ownerConfirm = local.legacyClaim && !incoming.legacyClaim && incOwner.length > 0 &&
      incOwner === prevOwner && prevOwner === localDevice;
    // B1-R8：已见过稳定域主文档时，两台老设备的 bothLegacy 不能按 min-id 覆盖并清 claim，等真域主本人文档。
    let legacyClaim = local.legacyClaim && !migrationAdopt && !ownerConfirm &&
      !(bothLegacy && !stableOwnerKnown);
    let name = local.name;
    const epoch = Math.max(local.epoch, incoming.epoch);
    let revision = local.revision;

    let legacyTie = false;
    if (incOwner.length > 0) {
      if (owner.length === 0) {
        owner = incOwner;
      } else if (incOwner !== owner && bothLegacy) {
        if (stableOwnerKnown) {
          owner = stableOwnerSeen;
        } else {
          legacyTie = true;
          if (incOwner < owner) {
            owner = incOwner;
          }
        }
      } else if (migrationAdopt) {
        owner = incOwner;
      }
    }
    if (owner.length === 0) {
      owner = localDevice;
    }

    let senderTrusted = false;
    if (snd.length > 0) {
      if (prevOwner.length === 0) {
        senderTrusted = incOwner.length > 0 && snd === incOwner;
      } else {
        senderTrusted = snd === owner || snd === prevOwner;
      }
    }
    const legacyUnion = bothLegacy && local.revision === 0 && incoming.revision === 0;
    const acceptProtected = migrationAdopt ||
      (senderTrusted && incoming.revision >= local.revision && !legacyUnion);
    if (acceptProtected) {
      if (incOwner.length > 0) {
        owner = incOwner;
      }
      if (SyncSpaceName.valid(incoming.name) !== null) {
        name = incoming.name;
      }
      revision = incoming.revision;
    } else if (legacyTie) {
      if (name.trim().length === 0 && incoming.name.trim().length > 0) {
        name = incoming.name;
      }
    } else if (name.trim().length === 0 && SyncSpaceName.valid(incoming.name) !== null) {
      name = incoming.name;
    }
    if (name.trim().length === 0) {
      name = SyncSpaceName.DEFAULT_OLD_SPACE;
    }

    // 3) 设备表：可信域主的新文档是权威快照（被移出/换锁后的残留会被移除）；否则只并集+公告。
    const map = new Map<string, SpaceDevice>();
    let senderNameAccepted = false;
    if (acceptProtected) {
      for (let i = 0; i < incoming.devices.length; i++) {
        const d = incoming.devices[i];
        if (!isHexId(d.deviceId)) {
          continue;
        }
        const nd = d.clone();
        nd.lastSyncAt = d.deviceId === snd ? Math.max(d.lastSyncAt, now) : d.lastSyncAt;
        map.set(d.deviceId, nd);
      }
    } else {
      for (let i = 0; i < local.devices.length; i++) {
        map.set(local.devices[i].deviceId, local.devices[i].clone());
      }
      for (let i = 0; i < incoming.devices.length; i++) {
        const d = incoming.devices[i];
        if (!isHexId(d.deviceId)) {
          continue;
        }
        const existing = map.get(d.deviceId);
        if (existing === undefined) {
          const nd = d.clone();
          nd.role = d.viaLegacy ? ROLE_MEMBER : ROLE_PENDING;
          // 能力只认发布者自己的公告；不从第三方文档替别人声明新能力。
          nd.allDaySync = d.deviceId === snd ? d.allDaySync : false;
          if (d.deviceId === snd && d.name.length > 0) {
            senderNameAccepted = true;
            nd.nameRev = Math.max(d.nameRev, incoming.revision);
          }
          nd.lastSyncAt = d.deviceId === snd ? Math.max(d.lastSyncAt, now) : d.lastSyncAt;
          map.set(d.deviceId, nd);
        } else {
          const merged = existing.clone();
          if (d.deviceId === snd) {
            // 只按名字自己的来源版本 nameRev 判新旧：域主改别的东西抬高文档 revision，不会丢掉
            // 成员还没被域主收到的自改名；旧快照的 revision 低于名字来源版本时则必须忽略。
            if (d.name.length > 0 && d.name !== existing.name && incoming.revision >= existing.nameRev) {
              merged.name = d.name;
              merged.nameRev = Math.max(existing.nameRev, incoming.revision);
              senderNameAccepted = true;
            }
            merged.lastSyncAt = Math.max(existing.lastSyncAt, now);
            // 旧版本发布者文档没有能力列 → 保守降回 false；升级后重新自报 1 自动恢复。
            merged.allDaySync = d.allDaySync;
          }
          if (d.viaLegacy) {
            merged.viaLegacy = true;
          }
          map.set(d.deviceId, merged);
        }
      }
    }

    if (owner.length > 0) {
      const cur = map.get(owner);
      const o = cur === undefined ? new SpaceDevice() : cur.clone();
      o.deviceId = owner;
      o.role = ROLE_OWNER;
      map.set(owner, o);
    }
    if (localDevice.length > 0) {
      const cur = map.get(localDevice);
      if (cur === undefined) {
        const nd = new SpaceDevice();
        nd.deviceId = localDevice;
        nd.name = localName;
        nd.role = localDevice === owner ? ROLE_OWNER : (localViaLegacy ? ROLE_MEMBER : ROLE_PENDING);
        nd.viaLegacy = localViaLegacy;
        nd.lastSyncAt = now;
        map.set(localDevice, nd);
      } else {
        const nd = cur.clone();
        nd.role = localDevice === owner ? ROLE_OWNER : cur.role;
        // 只有比本机更新的域主文档才能用它的名字；同 revision 的旧快照 / 我自己刚改的名字不能互相盖掉。
        // nameRev 要跟着被采用的那个名字走。
        const ownerNewer = acceptProtected && incoming.revision > local.revision;
        const keepOwnerName = ownerNewer && cur.name.trim().length > 0;
        const prevLocal = local.device(localDevice);
        const localNameRev = prevLocal === null ? 0 : prevLocal.nameRev;
        nd.name = keepOwnerName ? cur.name : (localName.trim().length > 0 ? localName : cur.name);
        nd.nameRev = keepOwnerName ? cur.nameRev : (localName.trim().length > 0 ? localNameRev : cur.nameRev);
        nd.lastSyncAt = Math.max(cur.lastSyncAt, now);
        map.set(localDevice, nd);
      }
    }
    const devices: SpaceDevice[] = [];
    map.forEach((d: SpaceDevice) => {
      const nd = d.clone();
      if (nd.deviceId === owner) {
        nd.role = ROLE_OWNER;
      } else if (nd.role === ROLE_OWNER) {
        nd.role = nd.viaLegacy ? ROLE_MEMBER : ROLE_ADMIN;
      }
      devices.push(nd);
    });

    const left = new Set<string>();
    if (acceptProtected) {
      incoming.leftDevices.forEach((id: string) => {
        left.add(id);
      });
    } else {
      local.leftDevices.forEach((id: string) => {
        left.add(id);
      });
      incoming.leftDevices.forEach((id: string) => {
        left.add(id);
      });
    }
    left.delete(owner);

    // 4.5) 角色降级水位：权威文档整体接管；并列期按设备取较高水位（历史合法版本只增不减）。
    const caps = new Map<string, number>();
    if (acceptProtected) {
      incoming.roleSeqCaps.forEach((c: number, id: string) => {
        caps.set(id, c);
      });
    } else {
      local.roleSeqCaps.forEach((c: number, id: string) => {
        caps.set(id, c);
      });
      incoming.roleSeqCaps.forEach((c: number, id: string) => {
        const old = caps.get(id);
        if (old === undefined || c > old) {
          caps.set(id, c);
        }
      });
    }

    // 5) 事项设置（不属于受保护字段：按 (rev, updatedBy) 取新并确定性收敛）
    const events = new Map<string, EventMeta>();
    local.events.forEach((m: EventMeta, id: string) => {
      events.set(id, m);
    });
    incoming.events.forEach((inc: EventMeta, id: string) => {
      const mine = events.get(id);
      if (mine === undefined) {
        const nm = SpaceDocMerge.cloneMeta(inc);
        nm.creatorDevice = isHexId(inc.creatorDevice) ? inc.creatorDevice : '';
        events.set(id, nm);
        return;
      }
      const mineUpdated = mine.rev > inc.rev ||
        (mine.rev === inc.rev && (inc.updatedBy.length === 0 || mine.updatedBy >= inc.updatedBy));
      const base = mineUpdated ? mine : inc;
      const nm = SpaceDocMerge.cloneMeta(base);
      nm.todoId = id;
      nm.creatorDevice = mine.creatorDevice.length > 0 ? mine.creatorDevice : inc.creatorDevice;
      nm.creatorLeft = mine.creatorLeft || inc.creatorLeft;
      nm.rev = Math.max(mine.rev, inc.rev);
      events.set(id, nm);
    });
    // B3：老空间并列期只归一「迁移起点自动勾选」的老占位；成员新事项创建者保持该成员。
    const evIds = Array.from(events.keys());
    for (let i = 0; i < evIds.length; i++) {
      const m = events.get(evIds[i]) as EventMeta;
      const legacyPlaceholder = m.rev === 0 && m.updatedBy.length === 0;
      if (bothLegacy && legacyPlaceholder) {
        const nm = SpaceDocMerge.cloneMeta(m);
        nm.creatorDevice = owner;
        events.set(evIds[i], nm);
      } else if (m.creatorDevice.length === 0) {
        const nm = SpaceDocMerge.cloneMeta(m);
        nm.creatorDevice = owner;
        events.set(evIds[i], nm);
      }
    }

    const doc = new SpaceDoc();
    doc.name = name;
    doc.ownerDevice = owner;
    doc.epoch = epoch;
    doc.legacyClaim = legacyClaim;
    doc.devices = devices;
    doc.events = events;
    doc.leftDevices = left;
    doc.publisher = '';
    doc.revision = revision;
    doc.roleSeqCaps = caps;
    doc.stableOwner = legacyClaim ? stableOwnerSeen : '';
    doc.stableOwnerRev = legacyClaim ? stableOwnerRevSeen : 0;
    // 域主在合并中吸收了别人的公告 → revision+1，这份更新后的受保护状态才会被其余设备接受。
    if (localDevice.length > 0 && localDevice === doc.ownerDevice) {
      const baseRev = Math.max(doc.revision, local.revision, acceptProtected ? incoming.revision : 0);
      if (doc.protectedEquivalent(local)) {
        doc.revision = baseRev;
      } else {
        doc.revision = baseRev + 1;
        if (senderNameAccepted) {
          // 域主把收到的自改名锚在自己的新 revision 上：之后同一/更旧快照不能把刚收下的名字盖回旧名。
          for (let i = 0; i < doc.devices.length; i++) {
            if (doc.devices[i].deviceId === snd) {
              const nd = doc.devices[i].clone();
              nd.nameRev = doc.revision;
              doc.devices[i] = nd;
            }
          }
        }
      }
    }
    return doc;
  }

  /** 修改某条事项的同步设置（调用方已校验权限）。 */
  static withEventPolicy(doc: SpaceDoc, todoId: string, creatorDevice: string,
    policy: EventSyncPolicy, actorDevice: string): SpaceDoc {
    const old = doc.events.get(todoId);
    const m = new EventMeta();
    m.todoId = todoId;
    m.creatorDevice = (old !== undefined && old.creatorDevice.length > 0) ? old.creatorDevice : creatorDevice;
    m.policy = policy.clone();
    m.creatorLeft = old !== undefined ? old.creatorLeft : false;
    m.rev = (old === undefined ? 0 : old.rev) + 1;
    m.updatedBy = actorDevice;
    const events = new Map<string, EventMeta>();
    doc.events.forEach((v: EventMeta, k: string) => {
      events.set(k, v);
    });
    events.set(todoId, m);
    return SpaceDocMerge.copyDoc(doc, doc.devices, events, doc.leftDevices, '');
  }

  /** 老数据迁移：有版本但没元数据 → 自动已勾选、名单全部设备、创建者归域主。 */
  static legacyAutoCheck(doc: SpaceDoc, todoIds: string[]): SpaceDoc {
    let changed = false;
    const events = new Map<string, EventMeta>();
    doc.events.forEach((v: EventMeta, k: string) => {
      events.set(k, v);
    });
    for (let i = 0; i < todoIds.length; i++) {
      const id = todoIds[i];
      if (events.has(id)) {
        continue;
      }
      const m = new EventMeta();
      m.todoId = id;
      m.creatorDevice = doc.ownerDevice;
      m.policy = allDevicesPolicy();
      m.rev = 0;
      m.updatedBy = '';
      events.set(id, m);
      changed = true;
    }
    return changed ? SpaceDocMerge.copyDoc(doc, doc.devices, events, doc.leftDevices, '') : doc;
  }

  static transferOwner(doc: SpaceDoc, actor: string, newOwner: string): SpaceDoc | null {
    if (actor !== doc.ownerDevice || actor === newOwner) {
      return null;
    }
    const target = doc.device(newOwner);
    if (target === null || target.role === ROLE_PENDING || doc.leftDevices.has(newOwner)) {
      return null;
    }
    const devices: SpaceDevice[] = [];
    for (let i = 0; i < doc.devices.length; i++) {
      const d = doc.devices[i].clone();
      if (d.deviceId === newOwner) {
        d.role = ROLE_OWNER;
      } else if (d.deviceId === actor) {
        d.role = ROLE_ADMIN;
      }
      devices.push(d);
    }
    const nd = SpaceDocMerge.copyDoc(doc, devices, doc.events, doc.leftDevices, '');
    nd.ownerDevice = newOwner;
    nd.legacyClaim = false;
    nd.revision = doc.revision + 1;
    return nd;
  }

  /** 域主分配/升降角色；权限调低时把已见该设备最大 seq 写进水位（B1-R）。 */
  static assignRole(doc: SpaceDoc, actor: string, deviceId: string, role: string,
    maxSeqForDevice: number = 0): SpaceDoc | null {
    if (actor !== doc.ownerDevice) {
      return null;
    }
    if (deviceId === doc.ownerDevice || role === ROLE_OWNER) {
      return null;
    }
    if (role !== ROLE_ADMIN && role !== ROLE_MEMBER && role !== ROLE_PENDING) {
      return null;
    }
    const target = doc.device(deviceId);
    if (target === null || doc.leftDevices.has(deviceId)) {
      return null;
    }
    if (target.role === ROLE_PENDING && role === ROLE_PENDING) {
      return null;
    }
    const devices: SpaceDevice[] = [];
    for (let i = 0; i < doc.devices.length; i++) {
      const d = doc.devices[i].clone();
      if (d.deviceId === deviceId) {
        d.role = role;
      }
      devices.push(d);
    }
    const nd = SpaceDocMerge.copyDoc(doc, devices, doc.events, doc.leftDevices, '');
    nd.revision = doc.revision + 1;
    // 任何权限调低都写水位：管理者→成员/待分配，成员→待分配。
    const downgraded = (target.role === ROLE_ADMIN && role !== ROLE_ADMIN) ||
      (target.role === ROLE_MEMBER && role === ROLE_PENDING);
    if (downgraded) {
      const old = nd.roleSeqCaps.get(deviceId);
      nd.roleSeqCaps.set(deviceId, Math.max(old === undefined ? 0 : old, maxSeqForDevice));
    }
    return nd;
  }

  /** 换锁（移出）：移除设备、其创建的事项标 leftover；epoch+1；已见该设备最大 seq 写进水位。 */
  static rotate(doc: SpaceDoc, actor: string, remove: Set<string>,
    maxSeqByDevice: Map<string, number> | null = null): SpaceDoc | null {
    if (actor !== doc.ownerDevice) {
      return null;
    }
    const targets = new Set<string>();
    remove.forEach((id: string) => {
      if (id !== doc.ownerDevice && id !== actor) {
        targets.add(id);
      }
    });
    if (targets.size === 0) {
      return null;
    }
    const devices: SpaceDevice[] = [];
    for (let i = 0; i < doc.devices.length; i++) {
      if (!targets.has(doc.devices[i].deviceId)) {
        devices.push(doc.devices[i].clone());
      }
    }
    const events = new Map<string, EventMeta>();
    doc.events.forEach((m: EventMeta, id: string) => {
      if (targets.has(m.creatorDevice)) {
        const nm = new EventMeta();
        nm.todoId = m.todoId;
        nm.creatorDevice = m.creatorDevice;
        nm.policy = m.policy.clone();
        nm.creatorLeft = true;
        nm.rev = m.rev;
        nm.updatedBy = m.updatedBy;
        events.set(id, nm);
      } else {
        events.set(id, m);
      }
    });
    const left = new Set<string>();
    doc.leftDevices.forEach((id: string) => {
      if (!targets.has(id)) {
        left.add(id);
      }
    });
    const nd = SpaceDocMerge.copyDoc(doc, devices, events, left, '');
    nd.epoch = doc.epoch + 1;
    nd.legacyClaim = false;
    nd.revision = doc.revision + 1;
    targets.forEach((t: string) => {
      const seen = maxSeqByDevice !== null ? maxSeqByDevice.get(t) : undefined;
      const old = nd.roleSeqCaps.get(t);
      nd.roleSeqCaps.set(t, Math.max(old === undefined ? 0 : old, seen === undefined ? 0 : seen));
    });
    return nd;
  }

  static rotateAll(doc: SpaceDoc, actor: string, extraRemoved: Set<string>,
    maxSeqByDevice: Map<string, number> | null = null): SpaceDoc | null {
    if (actor !== doc.ownerDevice) {
      return null;
    }
    const targets = new Set<string>();
    extraRemoved.forEach((id: string) => {
      if (id !== doc.ownerDevice && id !== actor) {
        targets.add(id);
      }
    });
    const devices: SpaceDevice[] = [];
    for (let i = 0; i < doc.devices.length; i++) {
      if (!targets.has(doc.devices[i].deviceId)) {
        devices.push(doc.devices[i].clone());
      }
    }
    const events = new Map<string, EventMeta>();
    doc.events.forEach((m: EventMeta, id: string) => {
      if (targets.has(m.creatorDevice)) {
        const nm = new EventMeta();
        nm.todoId = m.todoId;
        nm.creatorDevice = m.creatorDevice;
        nm.policy = m.policy.clone();
        nm.creatorLeft = true;
        nm.rev = m.rev;
        nm.updatedBy = m.updatedBy;
        events.set(id, nm);
      } else {
        events.set(id, m);
      }
    });
    const left = new Set<string>();
    doc.leftDevices.forEach((id: string) => {
      if (!targets.has(id)) {
        left.add(id);
      }
    });
    const nd = SpaceDocMerge.copyDoc(doc, devices, events, left, '');
    nd.epoch = doc.epoch + 1;
    nd.legacyClaim = false;
    nd.revision = doc.revision + 1;
    targets.forEach((t: string) => {
      const seen = maxSeqByDevice !== null ? maxSeqByDevice.get(t) : undefined;
      const old = nd.roleSeqCaps.get(t);
      nd.roleSeqCaps.set(t, Math.max(old === undefined ? 0 : old, seen === undefined ? 0 : seen));
    });
    return nd;
  }

  static rename(doc: SpaceDoc, actor: string, rawName: string): SpaceDoc | null {
    if (actor !== doc.ownerDevice) {
      return null;
    }
    const valid = SyncSpaceName.valid(rawName);
    if (valid === null) {
      return null;
    }
    const nd = SpaceDocMerge.copyDoc(doc, doc.devices, doc.events, doc.leftDevices, '');
    nd.name = valid;
    nd.revision = doc.revision + 1;
    return nd;
  }

  /** 域主可改任意设备（含成员）的显示名——不改设备号；属受保护字段，revision +1。 */
  static renameDeviceByOwner(doc: SpaceDoc, actor: string, targetDeviceId: string, rawName: string): SpaceDoc | null {
    if (actor !== doc.ownerDevice) {
      return null;
    }
    let exists = targetDeviceId === actor;
    for (let i = 0; i < doc.devices.length; i++) {
      if (doc.devices[i].deviceId === targetDeviceId) {
        exists = true;
      }
    }
    if (!exists) {
      return null;
    }
    const valid = SyncDeviceName.valid(rawName);
    if (valid === null) {
      return null;
    }
    const devices: SpaceDevice[] = [];
    const nextRev = doc.revision + 1;
    for (let i = 0; i < doc.devices.length; i++) {
      const d = doc.devices[i].clone();
      if (d.deviceId === targetDeviceId) {
        d.name = valid;
        d.nameRev = nextRev;
      }
      devices.push(d);
    }
    const nd = SpaceDocMerge.copyDoc(doc, devices, doc.events, doc.leftDevices, '');
    nd.revision = nextRev;
    return nd;
  }

  static renameDevice(doc: SpaceDoc, actor: string, rawName: string): SpaceDoc | null {
    const valid = SyncDeviceName.valid(rawName);
    if (valid === null) {
      return null;
    }
    const nextRev = actor === doc.ownerDevice ? doc.revision + 1 : doc.revision;
    const devices: SpaceDevice[] = [];
    for (let i = 0; i < doc.devices.length; i++) {
      const d = doc.devices[i].clone();
      if (d.deviceId === actor) {
        d.name = valid;
        d.nameRev = Math.max(d.nameRev, nextRev);
      }
      devices.push(d);
    }
    const nd = SpaceDocMerge.copyDoc(doc, devices, doc.events, doc.leftDevices, '');
    nd.revision = nextRev;
    return nd;
  }
}

/** 按空间文档决定本机可见 / 可发出的版本。 */
export class SyncVisibility {
  static localVisible(doc: SpaceDoc | null, todoId: string, localDevice: string): boolean {
    if (doc === null) {
      return true;
    }
    if (doc.roleOf(localDevice) === ROLE_PENDING) {
      return false;
    }
    const meta = doc.events.get(todoId);
    if (meta === undefined) {
      return true;
    }
    const creator = meta.creatorDevice.length > 0 ? meta.creatorDevice : doc.ownerDevice;
    if (creator === localDevice) {
      return true;
    }
    if (!meta.policy.enabled) {
      return false;
    }
    return SyncAccessRules.recipients(meta.policy, doc.assignedDevices(), creator).has(localDevice);
  }

  static outgoingVisible(doc: SpaceDoc | null, todoId: string, localDevice: string): boolean {
    if (doc === null) {
      return true;
    }
    if (doc.roleOf(localDevice) === ROLE_PENDING) {
      return false;
    }
    const meta = doc.events.get(todoId);
    if (meta === undefined) {
      return true;
    }
    if (!meta.policy.enabled) {
      return false;
    }
    return SyncVisibility.localVisible(doc, todoId, localDevice);
  }

  static filterLocalVersions(doc: SpaceDoc | null, versions: SyncVersion[], localDevice: string): SyncVersion[] {
    if (doc === null) {
      return versions;
    }
    const out: SyncVersion[] = [];
    for (let i = 0; i < versions.length; i++) {
      if (SyncVisibility.localVisible(doc, versions[i].todoId, localDevice)) {
        out.push(versions[i]);
      }
    }
    return out;
  }

  static filterOutgoingVersions(doc: SpaceDoc | null, versions: SyncVersion[], localDevice: string): SyncVersion[] {
    if (doc === null) {
      return versions;
    }
    const out: SyncVersion[] = [];
    for (let i = 0; i < versions.length; i++) {
      if (SyncVisibility.outgoingVisible(doc, versions[i].todoId, localDevice)) {
        out.push(versions[i]);
      }
    }
    return out;
  }

  /**
   * 旧版互操作（≤3.22.3 收到 kind=bellnote 且 allDay=true 会判 bad-kind、整份拒收）：
   * 空间里全部参与设备都自报 allDaySync 才发送带 allDay 的 bellnote 版本；有旧版在场时只暂缓这些版本，
   * 本机数据保留，旧版不受影响。与 Android SyncBellnoteAllDay.filterOutgoingVersions 同一规则。
   */
  static filterBellnoteAllDayOutgoing(doc: SpaceDoc | null, versions: SyncVersion[], localDevice: string): SyncVersion[] {
    const visible = SyncVisibility.filterOutgoingVersions(doc, versions, localDevice);
    if (doc === null || doc.allDevicesSupportBellnoteAllDay()) {
      return visible;
    }
    const out: SyncVersion[] = [];
    for (let i = 0; i < visible.length; i++) {
      const c = visible[i].content;
      if (!(c.kind === KIND_BELLNOTE && c.allDay)) {
        out.push(visible[i]);
      }
    }
    return out;
  }

  static canEditEvent(doc: SpaceDoc | null, todoId: string, actorDevice: string): boolean {
    if (doc === null) {
      return true;
    }
    const role = doc.roleOf(actorDevice);
    if (role === ROLE_PENDING) {
      return false;
    }
    const meta = doc.events.get(todoId);
    if (meta === undefined) {
      return true;
    }
    const creator = meta.creatorDevice.length > 0 ? meta.creatorDevice : doc.ownerDevice;
    return SyncAccessRules.canEditEvent(role, actorDevice, creator, meta.creatorLeft);
  }

  static canDeleteEverywhere(doc: SpaceDoc | null, todoId: string, actorDevice: string): boolean {
    if (doc === null) {
      return true;
    }
    const role = doc.roleOf(actorDevice);
    if (role === ROLE_PENDING) {
      return false;
    }
    const meta = doc.events.get(todoId);
    if (meta === undefined) {
      return true;
    }
    const creator = meta.creatorDevice.length > 0 ? meta.creatorDevice : doc.ownerDevice;
    return SyncAccessRules.canDeleteEventEverywhere(role, actorDevice, creator, meta.creatorLeft);
  }
}

/** 一次「收到快照」的纯计划：合并文档 + 老数据自动已勾选 + 按角色水位过滤版本。 */
export class DocPrepareResult {
  doc: SpaceDoc = new SpaceDoc();
  localVersions: SyncVersion[] = [];
  incomingVersions: SyncVersion[] = [];
  rejectedUnauthorized: number = 0;
}

export class SyncDocMergeEngine {
  /** 版本作者的改动是否仍被最新角色表/降级水位允许（对齐 Android B1/B1-R）。 */
  static authorAllowed(doc: SpaceDoc, version: SyncVersion): boolean {
    const cap = doc.roleSeqCaps.get(version.deviceId);
    if (cap !== undefined && version.seq <= cap) {
      return true;
    }
    const role = doc.roleOf(version.deviceId);
    if (role === ROLE_PENDING) {
      return false;
    }
    const meta = doc.events.get(version.todoId);
    const creator = doc.creatorOf(version.todoId);
    const creatorLeft = meta !== undefined && meta.creatorLeft;
    return SyncAccessRules.canEditEvent(role, version.deviceId, creator, creatorLeft);
  }

  private static maxSeq(a: SyncVersion[], b: SyncVersion[], device: string): number {
    let out = 0;
    for (let i = 0; i < a.length; i++) {
      if (a[i].deviceId === device && a[i].seq > out) {
        out = a[i].seq;
      }
    }
    for (let i = 0; i < b.length; i++) {
      if (b[i].deviceId === device && b[i].seq > out) {
        out = b[i].seq;
      }
    }
    return out;
  }

  static prepare(localDoc: SpaceDoc, localVersions: SyncVersion[], incomingVersions: SyncVersion[],
    incomingDoc: SpaceDoc | null, sender: string, localDevice: string, localName: string,
    now: number): DocPrepareResult {
    const merged = SpaceDocMerge.merge(localDoc, incomingDoc, sender, localDevice, localName, now);
    const ids: string[] = [];
    const seen = new Set<string>();
    for (let i = 0; i < localVersions.length; i++) {
      if (!seen.has(localVersions[i].todoId)) {
        seen.add(localVersions[i].todoId);
        ids.push(localVersions[i].todoId);
      }
    }
    for (let i = 0; i < incomingVersions.length; i++) {
      if (!seen.has(incomingVersions[i].todoId)) {
        seen.add(incomingVersions[i].todoId);
        ids.push(incomingVersions[i].todoId);
      }
    }
    let doc = SpaceDocMerge.legacyAutoCheck(merged, ids);
    // B1-R 旧空间迁移窗口（还有 viaLegacy 老设备 / 本地仍 legacyClaim / 尚无域主）：
    // 所有出现在版本里的未知作者也登记为 viaLegacy 成员，并把已知最大 seq 写一次水位。
    // 覆盖「老成员一直不升级只发 v1/v2 无文档旧快照」和「域主本机早先收到的旧版本」。
    // 已有水位的作者（降级/移出/离任时写的）不重复登记，被移出的设备不会被拉回。
    let legacyWindow = localDoc.legacyClaim || localDoc.ownerDevice.length === 0;
    for (let i = 0; i < doc.devices.length; i++) {
      if (doc.devices[i].viaLegacy) {
        legacyWindow = true;
        break;
      }
    }
    if (legacyWindow) {
      const caps = new Map<string, number>();
      doc.roleSeqCaps.forEach((c: number, id: string) => {
        caps.set(id, c);
      });
      const devices: SpaceDevice[] = doc.devices.slice();
      const authors = new Set<string>();
      for (let i = 0; i < localVersions.length; i++) {
        if (isHexId(localVersions[i].deviceId)) {
          authors.add(localVersions[i].deviceId);
        }
      }
      for (let i = 0; i < incomingVersions.length; i++) {
        if (isHexId(incomingVersions[i].deviceId)) {
          authors.add(incomingVersions[i].deviceId);
        }
      }
      authors.forEach((a: string) => {
        const d = doc.device(a);
        if (d === null) {
          if (!caps.has(a)) {
            const nd = new SpaceDevice();
            nd.deviceId = a;
            nd.name = '';
            nd.role = ROLE_MEMBER;
            nd.viaLegacy = true;
            nd.lastSyncAt = now;
            devices.push(nd);
            caps.set(a, SyncDocMergeEngine.maxSeq(localVersions, incomingVersions, a));
          }
        } else if (d.viaLegacy && !caps.has(a)) {
          caps.set(a, SyncDocMergeEngine.maxSeq(localVersions, incomingVersions, a));
        }
      });
      doc.devices = devices;
      doc.roleSeqCaps = caps;
    }
    // 旧版 App（v1/v2 快照、没有空间文档）在老空间迁移期不按作者过滤：那时没有角色概念。
    const legacyIncoming = incomingDoc === null && (localDoc.legacyClaim || localDoc.ownerDevice.length === 0);
    const knownKeys = new Set<string>();
    for (let i = 0; i < localVersions.length; i++) {
      knownKeys.add(localVersions[i].key());
    }
    let rejected = 0;
    // 本机已落库的版本是既成事实，不因作者后来被降级而擦掉（删除墓碑被擦会让事项复活）。
    const localAllowed: SyncVersion[] = localVersions.slice();
    const incomingAllowed: SyncVersion[] = [];
    for (let i = 0; i < incomingVersions.length; i++) {
      const v = incomingVersions[i];
      const ok = legacyIncoming || knownKeys.has(v.key()) || SyncDocMergeEngine.authorAllowed(doc, v);
      if (!ok) {
        rejected++;
      } else {
        incomingAllowed.push(v);
      }
    }
    const r = new DocPrepareResult();
    r.doc = doc;
    r.localVersions = SyncVisibility.filterLocalVersions(doc, localAllowed, localDevice);
    r.incomingVersions = SyncVisibility.filterLocalVersions(doc, incomingAllowed, localDevice);
    r.rejectedUnauthorized = rejected;
    return r;
  }
}
