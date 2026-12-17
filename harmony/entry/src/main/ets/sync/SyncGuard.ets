/**
 * 同步冲突保护（本地写入口用）：某条待办在同步版本里处于「冲突未决」时，
 * 本机的编辑/删除必须被拒绝并提示先处理冲突（对齐 Android LocalWritePolicy.CONFLICT_BLOCKED）。
 *
 * 只读 bellnote_sync 偏好（enabled/versions_json/links_json）与 todo_ledger，不写任何文件；
 * 放在单独模块里，TodoOps 可以 import 它而不会和 SyncEngine 形成循环依赖。
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { loadLedger } from '../data/TodoLedger';
import { LedgerEntry } from '../model/ReconcileModel';
import { SyncVersion, TodoContent, KIND_BELLNOTE } from './SyncModels';
import { SyncLedger } from './SyncMath';

class GuardPair {
  d: string = '';
  s: number = 0;
}

class GuardContent {
  title: string = '';
  startMillis: number = 0;
  durationMinutes: number = 0;
  note: string | null = null;
  repeat: string = 'NONE';
  present: boolean = true;
}

class GuardVersion {
  todoId: string = '';
  deviceId: string = '';
  seq: number = 0;
  vector: GuardPair[] = [];
  content: GuardContent = new GuardContent();
}

class GuardLink {
  todoId: string = '';
  ledgerId: number = 0;
}

/** 当前处于冲突未决的 todoId 集合；未开启同步、或状态读不出来时返回 null（不拦）。 */
async function loadConflictIds(ctx: common.UIAbilityContext): Promise<Set<string> | null> {
  try {
    const p = await preferences.getPreferences(ctx, { name: 'bellnote_sync' });
    const enabled = await p.get('enabled', false);
    if (enabled !== true) {
      return null;
    }
    const raw = await p.get('versions_json', '');
    if (typeof raw !== 'string' || raw.length === 0) {
      return new Set<string>();
    }
    const arr = JSON.parse(raw) as GuardVersion[];
    if (!Array.isArray(arr)) {
      return null;
    }
    const ledger = new SyncLedger();
    for (let i = 0; i < arr.length; i++) {
      const s = arr[i];
      if (s === null || s === undefined || typeof s !== 'object' || s.content === null || s.content === undefined) {
        return null;
      }
      const v = new SyncVersion();
      v.todoId = s.todoId;
      v.deviceId = s.deviceId;
      v.seq = s.seq;
      v.vector = new Map<string, number>();
      if (!Array.isArray(s.vector)) {
        return null;
      }
      for (let j = 0; j < s.vector.length; j++) {
        v.vector.set(s.vector[j].d, s.vector[j].s);
      }
      const c = new TodoContent();
      c.title = s.content.title;
      c.startMillis = s.content.startMillis;
      c.durationMinutes = s.content.durationMinutes;
      c.note = s.content.note;
      c.repeat = s.content.repeat;
      c.present = s.content.present;
      c.kind = KIND_BELLNOTE;
      v.content = c;
      ledger.add(v);
    }
    const ids = new Set<string>();
    const conflicts = ledger.conflicts();
    for (let i = 0; i < conflicts.length; i++) {
      ids.add(conflicts[i].todoId);
    }
    return ids;
  } catch (e) {
    return null;
  }
}

async function conflictByLedgerId(ctx: common.UIAbilityContext, ledgerId: number): Promise<boolean> {
  try {
    const ids = await loadConflictIds(ctx);
    if (ids === null || ids.size === 0) {
      return false;
    }
    const p = await preferences.getPreferences(ctx, { name: 'bellnote_sync' });
    const raw = await p.get('links_json', '');
    if (typeof raw !== 'string' || raw.length === 0) {
      return false;
    }
    const links = JSON.parse(raw) as GuardLink[];
    if (!Array.isArray(links)) {
      return false;
    }
    for (let i = 0; i < links.length; i++) {
      if (links[i].ledgerId === ledgerId) {
        return ids.has(links[i].todoId);
      }
    }
    return false;
  } catch (e) {
    return false;
  }
}

/** 这条日历事件对应的账本行是不是同步冲突未决。 */
export async function isSyncConflictForEvent(ctx: common.UIAbilityContext, eventId: string): Promise<boolean> {
  try {
    if (eventId.length === 0 || eventId === '0') {
      return false;
    }
    const ledger = await loadLedger(ctx);
    if (ledger === null) {
      return false;
    }
    const list: LedgerEntry[] = ledger;
    for (let i = 0; i < list.length; i++) {
      if (list[i].eventId === eventId) {
        return await conflictByLedgerId(ctx, list[i].id);
      }
    }
    return false;
  } catch (e) {
    return false;
  }
}

/** 按账本行 id 判断冲突未决。 */
export async function isSyncConflictForLedgerId(ctx: common.UIAbilityContext, ledgerId: number): Promise<boolean> {
  return await conflictByLedgerId(ctx, ledgerId);
}
