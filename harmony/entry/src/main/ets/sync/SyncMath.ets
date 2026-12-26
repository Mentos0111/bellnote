/**
 * 跨设备同步 · 因果合并数学 + 首次认领计划（ArkTS 移植自 Android 3.22.0 VersionMath.kt）。
 * 只做纯计算：不读写存储、不打印任何待办正文。
 */
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import {
  SyncFormatException, SyncVersion, TodoContent, validateVersion, validateVersions, utf8Bytes
} from './SyncModels';

export function covers(a: Map<string, number>, b: Map<string, number>): boolean {
  let ok = true;
  b.forEach((v: number, k: string) => {
    const av = a.get(k);
    if (av === undefined || av < v) {
      ok = false;
    }
  });
  return ok;
}

export function joinVectors(a: Map<string, number>, b: Map<string, number>): Map<string, number> {
  const out = new Map<string, number>();
  a.forEach((v: number, k: string) => {
    out.set(k, v);
  });
  b.forEach((v: number, k: string) => {
    const old = out.get(k);
    if (old === undefined || v > old) {
      out.set(k, v);
    }
  });
  return out;
}

export function joinAll(vectors: Map<string, number>[]): Map<string, number> {
  let out = new Map<string, number>();
  for (let i = 0; i < vectors.length; i++) {
    out = joinVectors(out, vectors[i]);
  }
  return out;
}

export function extendVector(versions: SyncVersion[], deviceId: string, seq: number): Map<string, number> {
  const vectors: Map<string, number>[] = [];
  for (let i = 0; i < versions.length; i++) {
    vectors.push(versions[i].vector);
  }
  const out = joinAll(vectors);
  const old = out.get(deviceId);
  out.set(deviceId, old === undefined ? seq : Math.max(old, seq));
  return out;
}

export function vectorsEqual(a: Map<string, number>, b: Map<string, number>): boolean {
  if (a.size !== b.size) {
    return false;
  }
  let same = true;
  a.forEach((v: number, k: string) => {
    if (b.get(k) !== v) {
      same = false;
    }
  });
  return same;
}

export function supersedes(candidate: SyncVersion, existing: SyncVersion): boolean {
  return candidate.key() !== existing.key() && !vectorsEqual(candidate.vector, existing.vector) &&
    covers(candidate.vector, existing.vector);
}

export function compareVersion(a: SyncVersion, b: SyncVersion): number {
  if (a.todoId < b.todoId) {
    return -1;
  }
  if (a.todoId > b.todoId) {
    return 1;
  }
  if (a.deviceId < b.deviceId) {
    return -1;
  }
  if (a.deviceId > b.deviceId) {
    return 1;
  }
  return a.seq - b.seq;
}

export class TodoOutcome {
  todoId: string = '';
  heads: SyncVersion[] = [];
  content: TodoContent | null = null;
  conflict: boolean = false;
  base: TodoContent | null = null;
}

export class SyncLedger {
  private versions: Map<string, SyncVersion> = new Map<string, SyncVersion>();

  constructor(initial?: SyncVersion[]) {
    if (initial !== undefined) {
      for (let i = 0; i < initial.length; i++) {
        this.add(initial[i]);
      }
    }
  }

  add(version: SyncVersion): boolean {
    const err = validateVersion(version);
    if (err.length > 0) {
      throw new SyncFormatException(err);
    }
    const existing = this.versions.get(version.key());
    if (existing !== undefined) {
      if (existing.todoId === version.todoId && existing.deviceId === version.deviceId &&
        existing.seq === version.seq && existing.content.sameAs(version.content) &&
        vectorsEqual(existing.vector, version.vector)) {
        return false;
      }
      throw new SyncFormatException('version-collision');
    }
    this.versions.set(version.key(), version);
    return true;
  }

  addAll(incoming: SyncVersion[]): number {
    let added = 0;
    for (let i = 0; i < incoming.length; i++) {
      if (this.add(incoming[i])) {
        added++;
      }
    }
    return added;
  }

  all(): SyncVersion[] {
    const out: SyncVersion[] = [];
    this.versions.forEach((v: SyncVersion) => {
      out.push(v);
    });
    out.sort((a: SyncVersion, b: SyncVersion) => compareVersion(a, b));
    return out;
  }

  versionsOf(todoId: string): SyncVersion[] {
    const out: SyncVersion[] = [];
    this.versions.forEach((v: SyncVersion) => {
      if (v.todoId === todoId) {
        out.push(v);
      }
    });
    out.sort((a: SyncVersion, b: SyncVersion) => {
      if (a.deviceId !== b.deviceId) {
        return a.deviceId < b.deviceId ? -1 : 1;
      }
      return a.seq - b.seq;
    });
    return out;
  }

  todoIds(): string[] {
    const seen = new Set<string>();
    const out: string[] = [];
    this.versions.forEach((v: SyncVersion) => {
      if (!seen.has(v.todoId)) {
        seen.add(v.todoId);
        out.push(v.todoId);
      }
    });
    out.sort();
    return out;
  }

  headsOf(todoId: string): SyncVersion[] {
    const vs = this.versionsOf(todoId);
    const out: SyncVersion[] = [];
    for (let i = 0; i < vs.length; i++) {
      const a = vs[i];
      let covered = false;
      for (let j = 0; j < vs.length; j++) {
        if (supersedes(vs[j], a)) {
          covered = true;
          break;
        }
      }
      if (!covered) {
        out.push(a);
      }
    }
    return out;
  }

  commonBase(todoId: string, heads: SyncVersion[]): SyncVersion | null {
    if (heads.length <= 1) {
      return null;
    }
    const headKeys = new Set<string>();
    for (let i = 0; i < heads.length; i++) {
      headKeys.add(heads[i].key());
    }
    let best: SyncVersion | null = null;
    let bestWeight = -1;
    const vs = this.versionsOf(todoId);
    for (let i = 0; i < vs.length; i++) {
      const v = vs[i];
      if (headKeys.has(v.key())) {
        continue;
      }
      let coveredByAll = true;
      for (let j = 0; j < heads.length; j++) {
        if (!covers(heads[j].vector, v.vector)) {
          coveredByAll = false;
          break;
        }
      }
      if (!coveredByAll) {
        continue;
      }
      let weight = 0;
      v.vector.forEach((x: number) => {
        weight += x;
      });
      if (weight > bestWeight || (weight === bestWeight && best !== null && v.key() < best.key())) {
        best = v;
        bestWeight = weight;
      }
    }
    return best;
  }

  outcome(todoId: string): TodoOutcome {
    const o = new TodoOutcome();
    o.todoId = todoId;
    const heads = this.headsOf(todoId);
    o.heads = heads;
    if (heads.length === 0) {
      return o;
    }
    const norm: TodoContent[] = [];
    for (let i = 0; i < heads.length; i++) {
      norm.push(heads[i].content.normalized());
    }
    const first = norm[0];
    let same = true;
    for (let i = 1; i < norm.length; i++) {
      const it = norm[i];
      const sameIgnoringOwner = it.sameAs(first) ||
        (it.isCalendar() && first.isCalendar() && it.sameSyncedFields(first));
      if (!sameIgnoringOwner) {
        same = false;
        break;
      }
    }
    if (same) {
      const sorted = heads.slice();
      sorted.sort((a: SyncVersion, b: SyncVersion) => {
        if (a.deviceId !== b.deviceId) {
          return a.deviceId < b.deviceId ? -1 : 1;
        }
        return a.seq - b.seq;
      });
      const content = sorted[0].content.normalized();
      o.content = content.present ? content : null;
      o.conflict = false;
      return o;
    }
    const base = this.commonBase(todoId, heads);
    o.conflict = true;
    o.base = base === null ? null : base.content.normalized();
    o.content = (base !== null && base.content.normalized().present) ? base.content.normalized() : null;
    return o;
  }

  outcomes(): TodoOutcome[] {
    const out: TodoOutcome[] = [];
    const ids = this.todoIds();
    for (let i = 0; i < ids.length; i++) {
      out.push(this.outcome(ids[i]));
    }
    return out;
  }

  conflicts(): TodoOutcome[] {
    const out: TodoOutcome[] = [];
    const all = this.outcomes();
    for (let i = 0; i < all.length; i++) {
      if (all[i].conflict) {
        out.push(all[i]);
      }
    }
    return out;
  }

  merged(incoming: SyncVersion[]): SyncLedger {
    return new SyncLedger(this.all().concat(incoming));
  }

  localVersion(todoId: string, content: TodoContent, deviceId: string, seq: number): SyncVersion {
    const v = new SyncVersion();
    v.todoId = todoId;
    v.deviceId = deviceId;
    v.seq = seq;
    v.vector = extendVector(this.versionsOf(todoId), deviceId, seq);
    v.content = content.normalized();
    this.add(v);
    return v;
  }

  /**
   * 用户选定了某个 head（对齐 Android SyncLedger.resolve）：
   * 生成一条向量覆盖当前所有分支的新版本（内容 = 选中的那个 head 的整条内容），加入账本并返回。
   * 选中的 key 不是当前 head / 这条并不在冲突里 → 抛 bad-choice / not-in-conflict。
   */
  resolve(todoId: string, chosenKey: string, deviceId: string, seq: number): SyncVersion {
    const outcome = this.outcome(todoId);
    if (!outcome.conflict) {
      throw new SyncFormatException('not-in-conflict');
    }
    let chosen: SyncVersion | null = null;
    for (let i = 0; i < outcome.heads.length; i++) {
      if (outcome.heads[i].key() === chosenKey) {
        chosen = outcome.heads[i];
        break;
      }
    }
    if (chosen === null) {
      throw new SyncFormatException('bad-choice');
    }
    const v = new SyncVersion();
    v.todoId = todoId;
    v.deviceId = deviceId;
    v.seq = seq;
    v.vector = extendVector(this.versionsOf(todoId), deviceId, seq);
    v.content = chosen.content.normalized();
    this.add(v);
    return v;
  }
}

export class ImportDiff {
  added: number = 0;
  changed: number = 0;
  deleted: number = 0;
  conflicts: number = 0;
  conflictIds: string[] = [];
}

export function diffLedger(before: Map<string, TodoContent>, after: TodoOutcome[]): ImportDiff {
  const afterById = new Map<string, TodoOutcome>();
  for (let i = 0; i < after.length; i++) {
    afterById.set(after[i].todoId, after[i]);
  }
  const ids = new Set<string>();
  before.forEach((v: TodoContent, k: string) => {
    ids.add(k);
  });
  afterById.forEach((v: TodoOutcome, k: string) => {
    ids.add(k);
  });
  const diff = new ImportDiff();
  ids.forEach((id: string) => {
    const bRaw = before.get(id);
    const aRaw = afterById.get(id);
    const b = (bRaw !== undefined && bRaw.normalized().present) ? bRaw.normalized() : null;
    const aContent = aRaw === undefined ? null : aRaw.content;
    const a = (aContent !== null && aContent.normalized().present) ? aContent.normalized() : null;
    if (b === null && a !== null) {
      diff.added++;
    } else if (b !== null && a === null) {
      diff.deleted++;
    } else if (b !== null && a !== null && !b.sameAs(a)) {
      diff.changed++;
    }
  });
  for (let i = 0; i < after.length; i++) {
    if (after[i].conflict) {
      diff.conflicts++;
      diff.conflictIds.push(after[i].todoId);
    }
  }
  return diff;
}

export class ImportPlan {
  before: Map<string, TodoContent> = new Map<string, TodoContent>();
  outcomes: TodoOutcome[] = [];
  diff: ImportDiff = new ImportDiff();
  rekeys: Map<string, string> = new Map<string, string>();
  relabels: Map<string, string> = new Map<string, string>();
  mergedVersions: SyncVersion[] = [];
  /** 已被接收方可见性/作者门槛过滤、并按规范 id relabel 后本包带来的版本（稳定摘要比较用）。 */
  incomingVersions: SyncVersion[] = [];
  fingerprint: string = '';
}

function dedupeKey(content: TodoContent): string {
  return content.kind + '\u0000' + content.title.trim() + '\u0000' + content.startMillis;
}

function matchableContent(ledger: SyncLedger, id: string, ownOnly: boolean, deviceId: string): TodoContent | null {
  const vs = ledger.versionsOf(id);
  if (vs.length === 0) {
    return null;
  }
  for (let i = 0; i < vs.length; i++) {
    const isOwn = vs[i].deviceId === deviceId;
    if (ownOnly && !isOwn) {
      return null;
    }
    if (!ownOnly && isOwn) {
      return null;
    }
  }
  const outcome = ledger.outcome(id);
  if (outcome.conflict || outcome.heads.length === 0) {
    return null;
  }
  const content = outcome.heads[0].content.normalized();
  if (content.title.trim().length === 0 || content.startMillis === 0) {
    return null;
  }
  return content;
}

class ActivePair {
  id: string = '';
  content: TodoContent = new TodoContent();
}

export function planImport(localVersions: SyncVersion[], localActive: ActivePair[],
  incoming: SyncVersion[], deviceId: string): ImportPlan {
  let err = validateVersions(localVersions);
  if (err.length > 0) {
    throw new SyncFormatException(err);
  }
  err = validateVersions(incoming);
  if (err.length > 0) {
    throw new SyncFormatException(err);
  }
  const local = new SyncLedger(localVersions);
  const remote = new SyncLedger(incoming);

  const soloIds: string[] = [];
  const localIds = local.todoIds();
  for (let i = 0; i < localIds.length; i++) {
    const vs = local.versionsOf(localIds[i]);
    let allOwn = true;
    for (let j = 0; j < vs.length; j++) {
      if (vs[j].deviceId !== deviceId) {
        allOwn = false;
        break;
      }
    }
    if (allOwn) {
      soloIds.push(localIds[i]);
    }
  }

  const incomingIdByKey = new Map<string, string>();
  for (let i = 0; i < incoming.length; i++) {
    incomingIdByKey.set(incoming[i].key(), incoming[i].todoId);
  }

  const overlapTargets = new Map<string, string>();
  for (let i = 0; i < soloIds.length; i++) {
    const id = soloIds[i];
    const vs = local.versionsOf(id);
    const targets = new Set<string>();
    for (let j = 0; j < vs.length; j++) {
      const t = incomingIdByKey.get(vs[j].key());
      if (t !== undefined) {
        targets.add(t);
      }
    }
    if (targets.size === 1) {
      targets.forEach((t: string) => {
        overlapTargets.set(id, t);
      });
    }
  }
  const overlapCounts = new Map<string, number>();
  overlapTargets.forEach((t: string) => {
    const old = overlapCounts.get(t);
    overlapCounts.set(t, old === undefined ? 1 : old + 1);
  });

  const localSoloMap = new Map<string, string>();
  const localSoloDup = new Set<string>();
  for (let i = 0; i < soloIds.length; i++) {
    const id = soloIds[i];
    if (overlapTargets.has(id)) {
      continue;
    }
    const content = matchableContent(local, id, true, deviceId);
    if (content === null) {
      continue;
    }
    const key = dedupeKey(content);
    if (localSoloMap.has(key)) {
      localSoloDup.add(key);
    } else {
      localSoloMap.set(key, id);
    }
  }
  localSoloDup.forEach((key: string) => {
    localSoloMap.delete(key);
  });

  const remoteCandidates = new Map<string, string[]>();
  const remoteIds = remote.todoIds();
  for (let i = 0; i < remoteIds.length; i++) {
    const id = remoteIds[i];
    const content = matchableContent(remote, id, false, deviceId);
    if (content === null) {
      continue;
    }
    const key = dedupeKey(content);
    const arr = remoteCandidates.get(key);
    if (arr === undefined) {
      remoteCandidates.set(key, [id]);
    } else {
      arr.push(id);
    }
  }

  const relabels = new Map<string, string>();
  const rekeys = new Map<string, string>();
  const usedRemote = new Set<string>();

  const adopt = (localId: string, remoteId: string): void => {
    const canonical = localId <= remoteId ? localId : remoteId;
    if (localId !== canonical) {
      relabels.set(localId, canonical);
      rekeys.set(localId, canonical);
    }
    if (remoteId !== canonical) {
      relabels.set(remoteId, canonical);
    }
  };

  overlapTargets.forEach((remoteId: string, localId: string) => {
    const cnt = overlapCounts.get(remoteId);
    if (cnt === undefined || cnt !== 1) {
      return;
    }
    if (!usedRemote.has(remoteId)) {
      usedRemote.add(remoteId);
      adopt(localId, remoteId);
    }
  });

  localSoloMap.forEach((localId: string, key: string) => {
    const matches = remoteCandidates.get(key);
    if (matches === undefined || matches.length !== 1) {
      return;
    }
    const remoteId = matches[0];
    if (usedRemote.has(remoteId)) {
      return;
    }
    usedRemote.add(remoteId);
    adopt(localId, remoteId);
  });

  const relabel = (v: SyncVersion): SyncVersion => {
    const target = relabels.get(v.todoId);
    return target === undefined ? v : v.withTodoId(target);
  };

  const localAll = local.all();
  const incomingRelabeled: SyncVersion[] = [];
  for (let i = 0; i < incoming.length; i++) {
    incomingRelabeled.push(relabel(incoming[i]));
  }
  const toMerge: SyncVersion[] = [];
  for (let i = 0; i < localAll.length; i++) {
    toMerge.push(relabel(localAll[i]));
  }
  for (let i = 0; i < incomingRelabeled.length; i++) {
    toMerge.push(incomingRelabeled[i]);
  }
  const merged = new SyncLedger(toMerge);
  const outcomes = merged.outcomes();

  const before = new Map<string, TodoContent>();
  for (let i = 0; i < localActive.length; i++) {
    const p = localActive[i];
    const mapped = relabels.get(p.id);
    before.set(mapped === undefined ? p.id : mapped, p.content.normalized());
  }
  const diff = diffLedger(before, outcomes);
  const mergedAll = merged.all();

  const plan = new ImportPlan();
  plan.before = before;
  plan.outcomes = outcomes;
  plan.diff = diff;
  plan.rekeys = rekeys;
  plan.relabels = relabels;
  plan.mergedVersions = mergedAll;
  plan.incomingVersions = incomingRelabeled;
  plan.fingerprint = planFingerprint(mergedAll, before, rekeys, deviceId);
  return plan;
}

export function sha256Hex(bytes: Uint8Array): string {
  const md = cryptoFramework.createMd('SHA256');
  md.updateSync({ data: bytes });
  const out = md.digestSync().data;
  let s = '';
  for (let i = 0; i < out.length; i++) {
    const v = out[i] & 0xff;
    s += (v < 16 ? '0' : '') + v.toString(16);
  }
  return s;
}

/** 预览/确认之间的状态指纹（对齐 Android SyncDigest.planFingerprint，同样 SHA-256 + 长格式）。 */
export function planFingerprint(merged: SyncVersion[], before: Map<string, TodoContent>,
  rekeys: Map<string, string>, deviceId: string): string {
  const md = cryptoFramework.createMd('SHA256');
  const feed = (bytes: Uint8Array): void => {
    md.updateSync({ data: lenPrefixed(bytes) });
  };
  const feedStr = (s: string): void => {
    feed(utf8Bytes(s));
  };
  // 注意：Android 的 bytesOf 是「4 字节长度 + 内容」，用于二进制（快照 bytes）；
  // str() = bytesOf(utf8(s))；快照本身前面也有长度。这里逐字节对齐。
  feedStr('bellnote-import-plan-v1');
  feedStr(deviceId);
  feed(encodedSnapshotBytes(merged));
  const ids: string[] = [];
  before.forEach((v: TodoContent, k: string) => {
    ids.push(k);
  });
  ids.sort();
  for (let i = 0; i < ids.length; i++) {
    const c = before.get(ids[i]) as TodoContent;
    const n = c.normalized();
    feedStr(ids[i]);
    feedStr(n.present ? '1' : '0');
    feedStr(n.title);
    feedStr(String(n.startMillis));
    feedStr(String(n.durationMinutes));
    feedStr(n.note === null ? '\u0000' : n.note);
    feedStr(n.repeat);
  }
  const rk: string[] = [];
  rekeys.forEach((v: string, k: string) => {
    rk.push(k);
  });
  rk.sort();
  for (let i = 0; i < rk.length; i++) {
    feedStr(rk[i]);
    const to = rekeys.get(rk[i]);
    feedStr(to === undefined ? '' : to);
  }
  const out = md.digestSync().data;
  let s = '';
  for (let i = 0; i < out.length; i++) {
    const v = out[i] & 0xff;
    s += (v < 16 ? '0' : '') + v.toString(16);
  }
  return s;
}

export function lenPrefixed(bytes: Uint8Array): Uint8Array {
  const out = new Uint8Array(bytes.length + 4);
  out[0] = (bytes.length >>> 24) & 0xff;
  out[1] = (bytes.length >>> 16) & 0xff;
  out[2] = (bytes.length >>> 8) & 0xff;
  out[3] = bytes.length & 0xff;
  out.set(bytes, 4);
  return out;
}

// 与 SyncSnapshot 编码的结果分离，避免循环依赖：由调用方注入编码函数。
let snapshotEncoder: ((v: SyncVersion[]) => Uint8Array) | null = null;

export function registerSnapshotEncoder(fn: (v: SyncVersion[]) => Uint8Array): void {
  snapshotEncoder = fn;
}

function encodedSnapshotBytes(v: SyncVersion[]): Uint8Array {
  if (snapshotEncoder === null) {
    throw new SyncFormatException('bad-fingerprint');
  }
  return snapshotEncoder(v);
}
