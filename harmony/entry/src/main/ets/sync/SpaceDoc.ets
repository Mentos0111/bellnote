/**
 * 同步空间的「空间文档」：空间名 + 设备名单/角色 + 每条事项的同步设置（创建者 / 是否同步 / 发给谁）。
 * ArkTS 移植自 Android 3.22.1 SyncAccessRules.kt + SyncSpaceDoc.kt（同一 wire 格式，BNDOC1）。
 *
 * 纯规则：不碰数据库/网络/界面。随加密快照 v3 一起走，只有随机 todoId，不含待办正文。
 * 安全边界：按正常安装的 App 内规则执行，防误操作和普通成员乱改，不防故意改客户端作弊。
 */
import { SyncVersion, isHexId } from './SyncModels';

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

  clone(): SpaceDevice {
    const d = new SpaceDevice();
    d.deviceId = this.deviceId;
    d.name = this.name;
    d.role = this.role;
    d.viaLegacy = this.viaLegacy;
    d.lastSyncAt = this.lastSyncAt;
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
    } else {
      const d = new SpaceDevice();
      d.deviceId = localDevice;
      d.name = localName;
      d.role = localDevice === this.ownerDevice ? ROLE_OWNER : ROLE_PENDING;
      d.viaLegacy = false;
      d.lastSyncAt = now;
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
    sb += 'pub=' + doc.publisher + '\n';
    const devs = doc.devices.slice();
    devs.sort((a: SpaceDevice, b: SpaceDevice) => a.deviceId < b.deviceId ? -1 : (a.deviceId > b.deviceId ? 1 : 0));
    for (let i = 0; i < devs.length; i++) {
      const d = devs[i];
      sb += 'dev=' + d.deviceId + '\t' + d.role + '\t' + (d.viaLegacy ? '1' : '0') + '\t' +
        Math.floor(d.lastSyncAt).toString() + '\t' + SpaceDocCodec.enc(d.name) + '\n';
    }
    const left = Array.from(doc.leftDevices);
    left.sort();
    for (let i = 0; i < left.length; i++) {
      sb += 'left=' + left[i] + '\n';
    }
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
        } else if (key === 'pub') {
          doc.publisher = isHexId(value) ? value : '';
        } else if (key === 'left') {
          if (isHexId(value)) {
            doc.leftDevices.add(value);
          }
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
    return d;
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
      doc.devices.push(d);
    }
    return doc;
  }

  static merge(local: SpaceDoc, incoming: SpaceDoc | null, sender: string, localDevice: string,
    localName: string, now: number): SpaceDoc {
    if (incoming === null) {
      return local.touchLocal(localDevice, localName, now);
    }
    const snd = (incoming.publisher.length > 0 && isHexId(incoming.publisher)) ? incoming.publisher : sender;
    let owner = local.ownerDevice;
    let legacyClaim = local.legacyClaim;
    let name = local.name;
    const epoch = Math.max(local.epoch, incoming.epoch);

    const incOwner = incoming.ownerDevice;
    if (incOwner.length > 0 && isHexId(incOwner)) {
      if (owner.length === 0) {
        owner = incOwner;
        legacyClaim = incoming.legacyClaim;
      } else if (incOwner !== owner) {
        if (legacyClaim && incoming.legacyClaim) {
          if (incOwner < owner) {
            owner = incOwner;
            legacyClaim = true;
          }
        } else if (snd === local.ownerDevice || local.ownerDevice.length === 0) {
          owner = incOwner;
          legacyClaim = incoming.legacyClaim;
        }
      } else {
        if (legacyClaim && !incoming.legacyClaim && snd === owner) {
          legacyClaim = false;
        }
      }
    }
    if (owner.length === 0) {
      owner = localDevice;
    }

    if (incoming.name.trim().length > 0 && SyncSpaceName.valid(incoming.name) !== null) {
      if (name.trim().length === 0) {
        name = incoming.name;
      } else if (incoming.name !== name &&
        (snd === owner || snd === local.ownerDevice || local.ownerDevice.length === 0)) {
        name = incoming.name;
      }
    }
    if (name.trim().length === 0) {
      name = SyncSpaceName.DEFAULT_OLD_SPACE;
    }

    const senderTrusted = snd.length > 0 && (snd === owner || snd === local.ownerDevice || local.ownerDevice.length === 0);

    const map = new Map<string, SpaceDevice>();
    for (let i = 0; i < local.devices.length; i++) {
      map.set(local.devices[i].deviceId, local.devices[i].clone());
    }
    for (let i = 0; i < incoming.devices.length; i++) {
      const d = incoming.devices[i];
      if (!isHexId(d.deviceId)) {
        continue;
      }
      const mine = map.get(d.deviceId);
      if (mine === undefined) {
        let role = ROLE_PENDING;
        if (d.deviceId === owner) {
          role = ROLE_OWNER;
        } else if (senderTrusted && d.role !== ROLE_OWNER) {
          role = d.role;
        } else if (d.viaLegacy && !senderTrusted) {
          role = ROLE_MEMBER;
        } else if (d.role === ROLE_MEMBER && d.viaLegacy) {
          role = ROLE_MEMBER;
        }
        const nd = d.clone();
        nd.role = role;
        nd.lastSyncAt = d.deviceId === snd ? Math.max(d.lastSyncAt, now) : d.lastSyncAt;
        map.set(d.deviceId, nd);
      } else {
        let merged = mine.clone();
        if (senderTrusted) {
          merged.role = d.role;
          merged.viaLegacy = mine.viaLegacy || d.viaLegacy;
          if (d.name.length > 0) {
            merged.name = d.name;
          }
          merged.lastSyncAt = Math.max(mine.lastSyncAt, d.lastSyncAt);
        } else {
          if (d.deviceId === snd && d.name.length > 0) {
            merged.name = d.name;
          }
          if (d.viaLegacy) {
            merged.viaLegacy = true;
          }
          merged.lastSyncAt = Math.max(mine.lastSyncAt, d.lastSyncAt);
        }
        if (d.deviceId === snd) {
          merged.lastSyncAt = Math.max(merged.lastSyncAt, now);
        }
        map.set(d.deviceId, merged);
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
        nd.role = localDevice === owner ? ROLE_OWNER : ROLE_PENDING;
        nd.lastSyncAt = now;
        map.set(localDevice, nd);
      } else {
        const nd = cur.clone();
        nd.role = localDevice === owner ? ROLE_OWNER : cur.role;
        nd.name = localName.trim().length > 0 ? localName : cur.name;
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
    local.leftDevices.forEach((id: string) => {
      left.add(id);
    });
    incoming.leftDevices.forEach((id: string) => {
      left.add(id);
    });
    left.delete(owner);

    const events = new Map<string, EventMeta>();
    local.events.forEach((m: EventMeta, id: string) => {
      events.set(id, m);
    });
    incoming.events.forEach((inc: EventMeta, id: string) => {
      const mine = events.get(id);
      if (mine === undefined) {
        const nm = new EventMeta();
        nm.todoId = inc.todoId;
        nm.creatorDevice = isHexId(inc.creatorDevice) ? inc.creatorDevice : owner;
        nm.policy = inc.policy.clone();
        nm.creatorLeft = inc.creatorLeft;
        nm.rev = inc.rev;
        nm.updatedBy = inc.updatedBy;
        events.set(id, nm);
        return;
      }
      const mineUpdated = mine.rev > inc.rev ||
        (mine.rev === inc.rev && (inc.updatedBy.length === 0 || mine.updatedBy >= inc.updatedBy));
      const base = mineUpdated ? mine : inc;
      let creator = mine.creatorDevice.length > 0 ? mine.creatorDevice : inc.creatorDevice;
      if (creator.length === 0) {
        creator = owner;
      }
      const nm = new EventMeta();
      nm.todoId = id;
      nm.creatorDevice = creator;
      nm.policy = base.policy.clone();
      nm.creatorLeft = mine.creatorLeft || inc.creatorLeft;
      nm.rev = Math.max(mine.rev, inc.rev);
      nm.updatedBy = base.updatedBy;
      events.set(id, nm);
    });

    const doc = new SpaceDoc();
    doc.name = name;
    doc.ownerDevice = owner;
    doc.epoch = epoch;
    doc.legacyClaim = legacyClaim;
    doc.devices = devices;
    doc.events = events;
    doc.leftDevices = left;
    doc.publisher = '';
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
    return nd;
  }

  static assignRole(doc: SpaceDoc, actor: string, deviceId: string, role: string): SpaceDoc | null {
    if (actor !== doc.ownerDevice) {
      return null;
    }
    if (deviceId === doc.ownerDevice || role === ROLE_OWNER) {
      return null;
    }
    if (role !== ROLE_ADMIN && role !== ROLE_MEMBER) {
      return null;
    }
    const target = doc.device(deviceId);
    if (target === null || doc.leftDevices.has(deviceId)) {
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
    return SpaceDocMerge.copyDoc(doc, devices, doc.events, doc.leftDevices, '');
  }

  /** 换锁（移出）：移除设备、其创建的事项标 leftover；epoch+1。 */
  static rotate(doc: SpaceDoc, actor: string, remove: Set<string>): SpaceDoc | null {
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
    return nd;
  }

  static rotateAll(doc: SpaceDoc, actor: string, extraRemoved: Set<string>): SpaceDoc | null {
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
    return nd;
  }

  static renameDevice(doc: SpaceDoc, actor: string, rawName: string): SpaceDoc | null {
    const valid = SyncDeviceName.valid(rawName);
    if (valid === null) {
      return null;
    }
    const devices: SpaceDevice[] = [];
    for (let i = 0; i < doc.devices.length; i++) {
      const d = doc.devices[i].clone();
      if (d.deviceId === actor) {
        d.name = valid;
      }
      devices.push(d);
    }
    return SpaceDocMerge.copyDoc(doc, devices, doc.events, doc.leftDevices, '');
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

/** 一次「收到快照」的纯计划：合并文档 + 老数据自动已勾选 + 过滤出本机可见版本。 */
export class DocPrepareResult {
  doc: SpaceDoc = new SpaceDoc();
  localVersions: SyncVersion[] = [];
  incomingVersions: SyncVersion[] = [];
}

export class SyncDocMergeEngine {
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
    const doc = SpaceDocMerge.legacyAutoCheck(merged, ids);
    const r = new DocPrepareResult();
    r.doc = doc;
    r.localVersions = SyncVisibility.filterLocalVersions(doc, localVersions, localDevice);
    r.incomingVersions = SyncVisibility.filterLocalVersions(doc, incomingVersions, localDevice);
    return r;
  }
}
