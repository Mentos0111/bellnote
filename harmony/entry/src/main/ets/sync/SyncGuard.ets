/**
 * 同步冲突保护（本地写入口用）：某条待办在同步版本里处于「冲突未决」时，
 * 本机的编辑/删除必须被拒绝并提示先处理冲突（对齐 Android LocalWritePolicy.CONFLICT_BLOCKED）。
 *
 * 只读 bellnote_sync 偏好（enabled/versions_json/links_json）与 todo_ledger，不写任何文件；
 * 放在单独模块里，TodoOps 可以 import 它而不会和 SyncEngine 形成循环依赖。
 *
 * 返回码（syncBlockCodeForEvent / syncBlockCodeForLedgerId）：
 *   ''                        = 允许（未开启同步，或这条不在冲突里）
 *   'conflict-pending'        = 冲突未决 → 拒绝并提示先处理冲突
 *   'sync-state-unreadable'   = 已开启同步但状态读不出来/坏了 → 保守拒绝（fail-closed），提示去同步页检查
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { loadLedger } from '../data/TodoLedger';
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

class GuardState {
  enabled: boolean = false;
  /** null = 已开启但版本状态读不出来（坏/类型不对）→ 保守拒绝 */
  ids: Set<string> | null = null;
}

async function loadGuardState(ctx: common.UIAbilityContext): Promise<GuardState> {
  const st = new GuardState();
  try {
    const p = await preferences.getPreferences(ctx, { name: 'bellnote_sync' });
    const enabled = await p.get('enabled', false);
    if (enabled !== true) {
      st.enabled = false;
      return st;
    }
    st.enabled = true;
    st.ids = null;
    const raw = await p.get('versions_json', '');
    if (typeof raw !== 'string') {
      return st;
    }
    if (raw.length === 0) {
      st.ids = new Set<string>();
      return st;
    }
    const arr = JSON.parse(raw) as GuardVersion[];
    if (!Array.isArray(arr)) {
      return st;
    }
    const ledger = new SyncLedger();
    for (let i = 0; i < arr.length; i++) {
      const s = arr[i];
      if (s === null || s === undefined || typeof s !== 'object' || s.content === null || s.content === undefined ||
        !Array.isArray(s.vector)) {
        return st;
      }
      const v = new SyncVersion();
      v.todoId = s.todoId;
      v.deviceId = s.deviceId;
      v.seq = s.seq;
      v.vector = new Map<string, number>();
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
    st.ids = ids;
    return st;
  } catch (e) {
    // 读不出来时保守：当作「已开启但状态不可知」，调用方据此拒绝本地写并给提示
    st.enabled = true;
    st.ids = null;
    return st;
  }
}

/** 已开启且需要判断时，读 links 并路由到具体 todoId 的冲突码。 */
async function blockCodeByLedgerId(ctx: common.UIAbilityContext, ledgerId: number): Promise<string> {
  try {
    const st = await loadGuardState(ctx);
    if (!st.enabled) {
      return '';
    }
    if (st.ids === null) {
      return 'sync-state-unreadable';
    }
    if (st.ids.size === 0) {
      return '';
    }
    const p = await preferences.getPreferences(ctx, { name: 'bellnote_sync' });
    const raw = await p.get('links_json', '');
    if (typeof raw !== 'string') {
      return 'sync-state-unreadable';
    }
    if (raw.length === 0) {
      // 有冲突版本却没有任何账本映射：无法判断这条属于谁 → 保守拒绝
      return 'sync-state-unreadable';
    }
    const links = JSON.parse(raw) as GuardLink[];
    if (!Array.isArray(links)) {
      return 'sync-state-unreadable';
    }
    for (let i = 0; i < links.length; i++) {
      if (links[i].ledgerId === ledgerId) {
        return st.ids.has(links[i].todoId) ? 'conflict-pending' : '';
      }
    }
    return '';
  } catch (e) {
    return 'sync-state-unreadable';
  }
}

/** 按账本行 id 判断：'' 允许 / 'conflict-pending' / 'sync-state-unreadable'。 */
export async function syncBlockCodeForLedgerId(ctx: common.UIAbilityContext, ledgerId: number): Promise<string> {
  return await blockCodeByLedgerId(ctx, ledgerId);
}

/** 这条日历事件对应的账本行是不是同步冲突未决（或同步状态读不出来）。 */
export async function syncBlockCodeForEvent(ctx: common.UIAbilityContext, eventId: string): Promise<string> {
  try {
    if (eventId.length === 0 || eventId === '0') {
      return '';
    }
    const st = await loadGuardState(ctx);
    if (!st.enabled) {
      return '';
    }
    if (st.ids === null) {
      return 'sync-state-unreadable';
    }
    if (st.ids.size === 0) {
      return '';
    }
    const ledger = await loadLedger(ctx);
    if (ledger === null) {
      return 'sync-state-unreadable';
    }
    for (let i = 0; i < ledger.length; i++) {
      if (ledger[i].eventId === eventId) {
        return await blockCodeByLedgerId(ctx, ledger[i].id);
      }
    }
    return '';
  } catch (e) {
    return 'sync-state-unreadable';
  }
}

/** 兼容旧调用：是否冲突未决（读不出来时也返回 true = 保守拒绝）。 */
export async function isSyncConflictForEvent(ctx: common.UIAbilityContext, eventId: string): Promise<boolean> {
  return (await syncBlockCodeForEvent(ctx, eventId)).length > 0;
}

export async function isSyncConflictForLedgerId(ctx: common.UIAbilityContext, ledgerId: number): Promise<boolean> {
  return (await syncBlockCodeForLedgerId(ctx, ledgerId)).length > 0;
}
